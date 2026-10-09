import CleanerCore
import Foundation

/// Where the app keeps its own state: `~/Library/Application Support/com.ahmede.DeletedAppCleaner`.
enum AppStorage {
    static let bundleID = "com.ahmede.DeletedAppCleaner"

    static func directory(home: String, _ base: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/\(base)/\(bundleID)", isDirectory: true)
    }
}

// MARK: - System vocabulary

/// Names of everything on the sealed system volume. A plain-name Library folder in this set belongs to macOS.
/// Harvested once per macOS build (≈1 s) and cached.
enum SystemVocabulary {
    private static let listedDirectories = [
        "/System/Library/CoreServices", "/System/Library/PrivateFrameworks", "/System/Library/Frameworks",
        "/System/Library/LaunchDaemons", "/System/Library/LaunchAgents", "/System/Library/ExtensionKit/Extensions",
        "/System/Library/Filesystems", "/System/Library/Extensions", "/System/Applications", "/System/Applications/Utilities",
        "/usr/libexec", "/usr/sbin", "/usr/bin",
    ]
    /// Helper executables and resources inside each framework.
    private static let frameworkSubfolders = ["Versions/A/Support", "Support", "Versions/A/Resources", "Resources",
                                              "Versions/A/XPCServices", "XPCServices"]

    static func load(home: String) -> Set<String> {
        let cache = AppStorage.directory(home: home, "Caches").appendingPathComponent("system-vocabulary-\(osBuild()).txt")
        if let text = try? String(contentsOf: cache, encoding: .utf8) {
            return Set(text.split(separator: "\n").map(String.init))
        }
        let vocabulary = harvest()
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? vocabulary.sorted().joined(separator: "\n").write(to: cache, atomically: true, encoding: .utf8)
        return vocabulary
    }

    static func harvest() -> Set<String> {
        let fm = FileManager.default
        var names = Set<String>()
        func add(_ raw: String) {
            var name = (raw as NSString).lastPathComponent
            if ["framework", "app", "bundle", "plist", "xpc", "appex", "kext", "fs", "dylib"].contains((name as NSString).pathExtension) {
                name = (name as NSString).deletingPathExtension
            }
            if name.hasPrefix("com.apple.") { name = String(name.dropFirst("com.apple.".count)) }
            let key = CandidateExtractor.normalizeName(name)
            if !key.isEmpty { names.insert(key) }
        }

        for directory in listedDirectories {
            (try? fm.contentsOfDirectory(atPath: directory))?.forEach(add)
        }
        for frameworksFolder in ["/System/Library/Frameworks", "/System/Library/PrivateFrameworks"] {
            for framework in (try? fm.contentsOfDirectory(atPath: frameworksFolder)) ?? [] where framework.hasSuffix(".framework") {
                for sub in frameworkSubfolders {
                    let path = "\(frameworksFolder)/\(framework)/\(sub)"
                    (try? fm.contentsOfDirectory(atPath: path))?.forEach(add)
                }
            }
        }
        // System launchd jobs: label components, program names and Mach service names.
        for folder in ["/System/Library/LaunchDaemons", "/System/Library/LaunchAgents"] {
            for file in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".plist") {
                guard let plist = NSDictionary(contentsOfFile: "\(folder)/\(file)") as? [String: Any] else { continue }
                let label = plist["Label"] as? String ?? ""
                label.split(separator: ".").dropFirst(2).forEach { add(String($0)) }
                if let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first { add(program) }
                for service in (plist["MachServices"] as? [String: Any] ?? [:]).keys {
                    service.split(separator: ".").dropFirst(2).forEach { add(String($0)) }
                }
            }
        }
        return names
    }

    private static func osBuild() -> String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &buffer, &size, nil, 0)
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
    }
}

// MARK: - Install history

enum InstallHistoryReader {
    /// System updates and security data files, not apps.
    private static let ignoredSources: Set<String> = ["softwareupdated", "XProtectUpdateService", "bootinstalld", "MRTConfigData"]

    static func load(path: String = "/Library/Receipts/InstallHistory.plist") -> InstallHistory {
        guard let entries = NSArray(contentsOfFile: path) as? [[String: Any]] else { return InstallHistory(records: []) }
        let records = entries.compactMap { entry -> InstallRecord? in
            guard let name = entry["displayName"] as? String, !name.isEmpty, let date = entry["date"] as? Date else { return nil }
            let source = entry["processName"] as? String ?? ""
            let identifiers = entry["packageIdentifiers"] as? [String] ?? []
            guard !ignoredSources.contains(source), !identifiers.allSatisfy({ $0.lowercased().hasPrefix("com.apple.") }) else { return nil }
            return InstallRecord(displayName: name, identifiers: identifiers, date: date, source: source)
        }
        return InstallHistory(records: records)
    }
}

// MARK: - Homebrew casks

enum CaskIndexLoader {
    static let resourceName = "cask-leftovers"

    /// The bundled index, or the repo copy when running the bare binary (`swift run`, `--list`).
    static func load(home: String) -> CaskIndex {
        let candidates = [Bundle.main.url(forResource: resourceName, withExtension: "json"),
                          URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/\(resourceName).json")]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([CaskEntry].self, from: data) {
                return CaskIndex(entries: entries, home: home)
            }
        }
        return CaskIndex(entries: [], home: home)
    }
}

// MARK: - Deletion log

/// Remembers which apps were installed at the last scan, and logs the ones that disappear.
struct DeletionLogStore: Sendable {
    let home: String

    private var directory: URL { AppStorage.directory(home: home, "Application Support") }
    private var snapshotURL: URL { directory.appendingPathComponent("installed-apps.json") }
    private var logURL: URL { directory.appendingPathComponent("deleted-apps.json") }

    /// Updates the log against the current scan. With `persist` false (the read-only `--list` mode) nothing is written.
    func update(with collected: InstalledAppCollector.Collected, now: Date, persist: Bool) -> DeletionLog {
        let decoder = JSONDecoder()
        let previous = (try? Data(contentsOf: snapshotURL)).flatMap { try? decoder.decode([SnapshotApp].self, from: $0) } ?? []
        let log = (try? Data(contentsOf: logURL)).flatMap { try? decoder.decode(DeletionLog.self, from: $0) } ?? DeletionLog(records: [])
        let updated = log.updated(previous: previous, index: collected.index, now: now)
        if persist {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? encoder.encode(collected.snapshot).write(to: snapshotURL, options: .atomic)
            try? encoder.encode(updated).write(to: logURL, options: .atomic)
        }
        return updated
    }
}

// MARK: - Pipeline

/// Collects installed apps and every evidence source, then scans. Shared by the UI and `--list`.
enum ScanPipeline {
    struct Result: Sendable {
        var index: InstalledAppIndex
        var apps: [DeletedApp]
    }

    /// - Parameter persist: whether to update the stored app snapshot and deletion log (false for `--list`).
    static func run(home: String, runningBundleIDs: Set<String>, ignoredKeys: Set<String>, persist: Bool,
                    progress: @escaping @Sendable (String) -> Void) async -> Result {
        let now = Date()
        progress("Finding installed apps")
        let collected = InstalledAppCollector(home: home, runningBundleIDs: runningBundleIDs).collect()
        progress("Loading evidence")
        let sources = EvidenceSources(installHistory: InstallHistoryReader.load(),
                                      deletionLog: DeletionLogStore(home: home).update(with: collected, now: now, persist: persist),
                                      casks: CaskIndexLoader.load(home: home))
        let safety = SafetyRules(ignoredKeys: ignoredKeys, systemVocabulary: SystemVocabulary.load(home: home))
        let matcher = OrphanMatcher(index: collected.index, safety: safety, sources: sources, now: now)
        let scanner = FileSystemScanner(home: home, hasFullDiskAccess: PermissionChecker.hasFullDiskAccess(home: home))
        let apps = await scanner.scan(matcher: matcher, progress: progress)
        return Result(index: collected.index, apps: apps)
    }
}
