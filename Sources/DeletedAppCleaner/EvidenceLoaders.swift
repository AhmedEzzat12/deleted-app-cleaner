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

    func previousSnapshot() -> [SnapshotApp] {
        (try? Data(contentsOf: snapshotURL)).flatMap { try? JSONDecoder().decode([SnapshotApp].self, from: $0) } ?? []
    }

    /// Updates the log against the current scan. With `persist` false (the read-only `--list` mode) nothing is written.
    func update(with collected: InstalledAppCollector.Collected, now: Date, persist: Bool) -> DeletionLog {
        let decoder = JSONDecoder()
        let previous = previousSnapshot()
        let log = (try? Data(contentsOf: logURL)).flatMap { try? decoder.decode(DeletionLog.self, from: $0) } ?? DeletionLog(records: [])
        let updated = log.updated(previous: previous, index: collected.index, now: now,
                                  pathExists: { FileManager.default.fileExists(atPath: $0) })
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
        var installed: [SnapshotApp]
        var localBuilds: [LocalBuildGroup]
        var inventory: ScanInventory
        /// Why the results deserve extra care; nothing is pre-checked then.
        var warning: String?
    }

    /// - Parameter persist: whether to update the stored app snapshot and deletion log (false for `--list`).
    static func run(home: String, runningBundleIDs: Set<String>, ignoredKeys: Set<String>, persist: Bool,
                    progress: @escaping @Sendable (String) -> Void) async -> Result {
        let now = Date()
        progress("Finding installed apps")
        let store = DeletionLogStore(home: home)
        let unmounted = SnapshotApp.onUnmountedVolumes(store.previousSnapshot()) { FileManager.default.fileExists(atPath: $0) }
        let collected = InstalledAppCollector(home: home, runningBundleIDs: runningBundleIDs, unmountedApps: unmounted).collect()
        progress("Loading evidence")
        let sources = EvidenceSources(installHistory: InstallHistoryReader.load(),
                                      deletionLog: store.update(with: collected, now: now, persist: persist && collected.isComplete),
                                      casks: CaskIndexLoader.load(home: home))
        let safety = SafetyRules(ignoredKeys: ignoredKeys, systemVocabulary: SystemVocabulary.load(home: home))
        let matcher = OrphanMatcher(index: collected.index, safety: safety, sources: sources, now: now)
        let scanner = FileSystemScanner(home: home, hasFullDiskAccess: PermissionChecker.hasFullDiskAccess(home: home))
        let candidates = scanner.candidates(progress: progress)
        var apps = await scanner.orphans(in: candidates, matcher: matcher, progress: progress)
        // Second opinion from LaunchServices, which knows apps Spotlight doesn't index.
        for position in apps.indices {
            apps[position].leftovers.removeAll { !$0.item.kind.isLaunchJob && LiveApps.installedApp(for: $0.owner, home: home) != nil }
        }
        apps.removeAll { $0.leftovers.isEmpty }
        let warning = collected.isComplete ? nil
            : "Spotlight didn't respond, so apps in unusual folders may be missing from the comparison. Nothing is pre-selected."
        let inventory = ScanInventory(apps: collected.apps, extraBundleIDs: collected.extraBundleIDs, extraNames: collected.extraNames,
                                      candidates: candidates, safety: safety, sources: sources)
        progress("Measuring \(collected.localBuildPaths.count) local builds")
        let localBuilds = await collectLocalBuilds(from: collected, inventory: inventory, scanner: scanner, home: home, now: now)
        let installed = collected.snapshot
            .filter { $0.bundleID != AppStorage.bundleID && UninstallPlanner.isUninstallable(path: $0.path, bundleID: $0.bundleID, home: home) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return Result(index: collected.index, apps: apps, installed: installed, localBuilds: localBuilds,
                      inventory: inventory, warning: warning)
    }

    /// Measures locally built copies (and optional enclosing build folders), groups them by app, and attaches
    /// orphaned Library data for apps that have no real installed copy.
    private static func collectLocalBuilds(from collected: InstalledAppCollector.Collected, inventory: ScanInventory,
                                           scanner: FileSystemScanner, home: String, now: Date) async -> [LocalBuildGroup] {
        guard !collected.localBuildPaths.isEmpty else { return [] }
        let currentBundle = Bundle.main.bundlePath
        var seenTargets = Set<String>()
        struct RawCopy {
            var bundleID: String
            var name: String
            var kind: LocalBuild
            var item: ScannedItem
            var buildFolderPath: String?
            var teamID: String?
            var containers: [String]
        }
        var rawCopies: [RawCopy] = []
        var folderPaths = Set<String>()

        for (appPath, kind) in collected.localBuildPaths {
            guard let bundle = InstalledAppCollector.readBundle(at: appPath, teamID: nil) else { continue }
            let signing = InstalledAppCollector.signingInfo(atPath: appPath)
            let targetPath: String
            let itemKind: LeftoverKind
            var folderPath: String?
            switch kind {
            case .product:
                targetPath = appPath
                itemKind = .localBuild
                if let folder = LocalBuild.buildFolder(for: appPath, home: home),
                   folder != currentBundle, !currentBundle.hasPrefix(folder + "/") {
                    folderPath = folder
                }
            case .archive:
                guard let archivePath = LocalBuild.archiveBundlePath(for: appPath, home: home) else { continue }
                targetPath = archivePath
                itemKind = .xcodeArchive
            }
            guard seenTargets.insert(targetPath).inserted else { continue }
            if let folderPath { folderPaths.insert(folderPath) }
            let item = ScannedItem(path: targetPath, kind: itemKind, scope: .user, identity: FileIdentity(path: targetPath))
            rawCopies.append(RawCopy(bundleID: bundle.bundleID, name: bundle.name ?? bundle.bundleID, kind: kind,
                                     item: item, buildFolderPath: folderPath, teamID: signing.teamID, containers: signing.containers))
        }

        // Never offer a build folder that encloses an `.xcarchive`.
        let archivePaths = rawCopies.filter { $0.kind == .archive }.map(\.item.path)
        let safeFolderPaths = folderPaths.filter { folder in !archivePaths.contains { $0.hasPrefix(folder + "/") } }

        let targetItems = rawCopies.map(\.item)
        let folderItems = safeFolderPaths.sorted().map {
            ScannedItem(path: $0, kind: .localBuild, scope: .user, identity: FileIdentity(path: $0))
        }
        let measured = await scanner.measure(targetItems + folderItems)
        let measuredByPath = Dictionary(measured.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })

        let copies: [LocalBuildCopy] = rawCopies.map { raw in
            let item = measuredByPath[raw.item.path] ?? raw.item
            let folderItem = raw.buildFolderPath.flatMap { safeFolderPaths.contains($0) ? measuredByPath[$0] : nil }
            return LocalBuildCopy(bundleID: raw.bundleID, name: raw.name, kind: raw.kind, item: item,
                                  buildFolderItem: folderItem, teamID: raw.teamID, containers: raw.containers)
        }

        // First group without data, then measure & attach Library data for apps with no real installed copy.
        let installedNamesByID = Dictionary(collected.snapshot.map { ($0.bundleID.lowercased(), $0.name) },
                                            uniquingKeysWith: { first, _ in first })
        var groups = LocalBuildGrouper.group(
            copies,
            isInstalled: { id in
                collected.index.isInstalled(bundleID: id)
                    || LiveApps.installedApp(for: .bundleID(id), home: home) != nil
            },
            installedName: { installedNamesByID[$0.lowercased()] }
        )

        for index in groups.indices where !groups[index].hasInstalledCopy {
            let group = groups[index]
            let records = group.copies.filter { !$0.bundleID.lowercased().hasSuffix(".xctrunner") }.map { copy in
                DeletedAppRecord(bundleID: copy.bundleID, name: copy.name, path: copy.item.path,
                                 noticedOn: now, teamID: copy.teamID, containers: copy.containers)
            }
            guard let primary = group.copies.first, !records.isEmpty else { continue }
            let synthetic = SnapshotApp(bundleID: group.bundleID, name: group.displayName,
                                        path: primary.item.path, teamID: primary.teamID, containers: primary.containers)
            var sources = inventory.sources
            sources.deletionLog = DeletionLog(records: records)
            let dataMatcher = OrphanMatcher(index: collected.index, safety: inventory.safety, sources: sources, now: now)
            let owned = UninstallPlanner.leftovers(of: synthetic, in: inventory.candidates, matcher: dataMatcher)
                .filter { !$0.item.kind.isLaunchJob && LiveApps.installedApp(for: $0.owner, home: home) == nil }
                .map(\.item)
            guard !owned.isEmpty else { continue }
            let measuredData = await scanner.measure(owned)
            groups[index].appData = UninstallPlanner.leftovers(of: synthetic, in: measuredData, matcher: dataMatcher).map { leftover in
                var item = leftover
                // Never pre-check test-build Library data by default: the developer may still want their local state.
                item.confidence = min(item.confidence, .medium)
                item.reason = "Data left by local builds of \(group.displayName) (no installed copy)"
                item.evidence = item.evidence.filter { $0.kind != .confirmedDeleted }
                item.evidence.insert(Evidence(.ownerNotInstalled, item.reason), at: 0)
                return item
            }
        }
        return groups
    }

    /// The app and everything it would leave behind, as one group. The app itself is the first item.
    static func uninstallPlan(for app: SnapshotApp, inventory: ScanInventory, home: String) async -> DeletedApp {
        let scanner = FileSystemScanner(home: home, hasFullDiskAccess: PermissionChecker.hasFullDiskAccess(home: home))
        let matcher = UninstallPlanner.matcher(removing: app, from: inventory, home: home, now: Date())
        let owned = UninstallPlanner.leftovers(of: app, in: inventory.candidates, matcher: matcher).map(\.item)
        let bundle = ScannedItem(path: app.path, kind: .application, scope: .user, identity: FileIdentity(path: app.path))
        var measured = await scanner.measure(owned + [bundle])
        let appItem = measured.firstIndex { $0.kind == .application }.map { measured.remove(at: $0) } ?? bundle
        var leftovers = UninstallPlanner.leftovers(of: app, in: measured, matcher: matcher)
        leftovers.sort { ($0.item.kind.displayName, $0.item.path) < ($1.item.kind.displayName, $1.item.path) }
        leftovers.insert(Leftover(item: appItem, owner: .bundleID(app.bundleID), confidence: .high, reason: "The app itself"), at: 0)
        return DeletedApp(id: app.path, displayName: app.name, ownerKeys: [app.bundleID], leftovers: leftovers)
    }
}
