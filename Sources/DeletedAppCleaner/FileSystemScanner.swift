import CleanerCore
import Foundation

/// Lists every catalog location, asks `OrphanMatcher` about each entry, measures survivors and groups them.
struct FileSystemScanner: Sendable {
    let home: String
    /// Without Full Disk Access, sandboxed app data is never opened: macOS would stop the scan for a privacy prompt.
    var hasFullDiskAccess = true

    /// Cap on files visited when measuring one leftover, so a huge cache can't stall the scan.
    private static let measureFileLimit = 200_000
    /// A measurement still running after this is assumed blocked by a privacy prompt; its size stays unknown.
    static let measureTimeout: TimeInterval = 10
    /// Kinds that hold other apps' sandboxed data, protected by "access data from other apps".
    static let protectedKinds: Set<LeftoverKind> = [.containers, .groupContainers, .applicationScripts]

    /// Every entry of every location, before any judgement.
    func candidates(progress: @Sendable (String) -> Void) -> [ScannedItem] {
        var candidates: [ScannedItem] = []
        for location in LeftoverLocations.all(home: home) {
            progress("Scanning \((location.path as NSString).abbreviatingWithTildeInPath)")
            candidates += listItems(in: location)
        }
        progress("Checking installer receipts")
        candidates += ReceiptInspector.receipts()
        return candidates
    }

    func orphans(in candidates: [ScannedItem], matcher: OrphanMatcher, progress: @Sendable (String) -> Void) async -> [DeletedApp] {
        // First pass without size/dates: cheap, drops everything installed or excluded.
        let orphans = candidates.filter { matcher.evaluate($0) != nil }
        progress("Measuring \(orphans.count) leftovers")
        let measured = await measure(orphans)
        // Second pass with modification dates, so recently used items get downgraded.
        let index = matcher.index
        return LeftoverGrouper.group(measured.compactMap(matcher.evaluate)) { !index.hasInstalledApps(vendor: $0) }
    }

    /// Adds sizes and dates, leaving them unknown where reading could trigger a privacy prompt.
    func measure(_ items: [ScannedItem]) async -> [ScannedItem] {
        let measurable = hasFullDiskAccess
        let blocked = BlockedKinds()
        return await withTaskGroup(of: ScannedItem.self) { group in
            for item in items {
                group.addTask {
                    // Size and dates stay unknown where opening the item could trigger a privacy prompt.
                    guard item.kind != .packageReceipt else { return item }
                    var unread = item
                    unread.activityUnknown = true
                    guard measurable || !Self.protectedKinds.contains(item.kind), !blocked.contains(item.kind) else { return unread }
                    let result = await Self.measure(item, timeout: Self.measureTimeout)
                    if result.size == nil { blocked.insert(item.kind) }
                    return result.size == nil ? unread : result
                }
            }
            var result: [ScannedItem] = []
            for await item in group { result.append(item) }
            return result
        }
    }

    private func listItems(in location: LeftoverLocation) -> [ScannedItem] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: location.path) else { return [] }
        return names.compactMap { name -> ScannedItem? in
            let path = (location.path as NSString).appendingPathComponent(name)
            if let required = location.requiredExtensions, !required.contains((name as NSString).pathExtension) { return nil }

            if location.identifiersOnly, !CandidateExtractor.isReverseDNS(name) { return nil }

            // lstat, not attributesOfItem: the latter also reads extended attributes, which inside another app's
            // data makes macOS stop the thread for an "access data from other apps" prompt.
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            let format = info.st_mode & S_IFMT
            let isSymlink = format == S_IFLNK
            if location.filesOnly, format == S_IFDIR { return nil }

            var item = ScannedItem(path: path, kind: location.kind, scope: location.scope, isSymlink: isSymlink)
            item.identity = FileIdentity(path: path)
            if location.kind.isLaunchJob {
                item.launchJob = Self.readLaunchJob(at: path)
                item.displayNameHint = item.launchJob?.program.flatMap(Self.appName(inPath:))
                // Who signed the program it runs: an installed app's team proves ownership.
                if let job = item.launchJob, job.programExists, let program = job.program {
                    item.signingTeamID = InstalledAppCollector.teamID(atPath: program)
                }
            }
            if location.kind == .privilegedHelper, format == S_IFREG {
                item.signingTeamID = InstalledAppCollector.teamID(atPath: path)
                item.hasDeveloperIDSignature = InstalledAppCollector.hasDeveloperIDSignature(atPath: path)
            }
            if hasFullDiskAccess, location.kind == .containers || location.kind == .groupContainers {
                item.declaredOwnerID = Self.containerOwner(at: path)
            }
            return item
        }
    }

    /// "/Applications/Jump Desktop Connect.app/Contents/MacOS/x" → "Jump Desktop Connect".
    static func appName(inPath path: String) -> String? {
        guard let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) else { return nil }
        let bundlePath = String(path[..<range.lowerBound])
        let name = (bundlePath as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// Owner recorded by containermanagerd. Readable only with Full Disk Access.
    static func containerOwner(at path: String) -> String? {
        let metadata = (path as NSString).appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let plist = NSDictionary(contentsOfFile: metadata) as? [String: Any] else { return nil }
        return plist["MCMMetadataIdentifier"] as? String
    }

    static func readLaunchJob(at path: String) -> LaunchJobInfo? {
        guard let plist = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
        let label = plist["Label"] as? String
        let program = LaunchTarget.resolve(program: plist["Program"] as? String, arguments: plist["ProgramArguments"] as? [String] ?? [])
        let associated = plist["AssociatedBundleIdentifiers"] as? [String]
            ?? (plist["AssociatedBundleIdentifiers"] as? String).map { [$0] } ?? []
        // Relative programs are resolved by launchd via PATH/BundleProgram; we can't judge them.
        guard let program, program.hasPrefix("/") else {
            return LaunchJobInfo(label: label, program: nil, programExists: true, associatedBundleIDs: associated)
        }
        return LaunchJobInfo(label: label, program: program, programExists: FileManager.default.fileExists(atPath: program),
                             associatedBundleIDs: associated)
    }

    /// `measure` with a time limit. A thread blocked by a privacy prompt can't be cancelled, so it is abandoned and
    /// the item comes back unmeasured.
    static func measure(_ item: ScannedItem, timeout: TimeInterval) async -> ScannedItem {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            DispatchQueue.global(qos: .userInitiated).async { once.resume(measure(item)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(item) }
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<ScannedItem, Never>?
        init(_ continuation: CheckedContinuation<ScannedItem, Never>) { self.continuation = continuation }
        func resume(_ item: ScannedItem) {
            lock.withLock {
                continuation?.resume(returning: item)
                continuation = nil
            }
        }
    }

    /// Kinds where a measurement timed out; the rest of that kind is skipped so stuck threads don't pile up.
    private final class BlockedKinds: @unchecked Sendable {
        private let lock = NSLock()
        private var kinds = Set<LeftoverKind>()
        func insert(_ kind: LeftoverKind) { lock.withLock { _ = kinds.insert(kind) } }
        func contains(_ kind: LeftoverKind) -> Bool { lock.withLock { kinds.contains(kind) } }
    }

    /// Adds allocated size and the newest modification date inside the item.
    static func measure(_ item: ScannedItem) -> ScannedItem {
        var item = item
        guard item.kind != .packageReceipt else { return item }
        let url = URL(fileURLWithPath: item.path)
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey, .isDirectoryKey]

        func sizeAndDate(_ url: URL) -> (Int64, Date?) {
            let values = try? url.resourceValues(forKeys: keys)
            let size = Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
            return (size, values?.contentModificationDate)
        }

        final class Flag { var value = false }
        let incomplete = Flag()  // some of it couldn't be read, so a recent change could have been missed
        var (total, newest) = sizeAndDate(url)
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
           let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { _, _ in incomplete.value = true; return true }) {
            var visited = 0
            for case let child as URL in enumerator {
                let (size, date) = sizeAndDate(child)
                total += size
                if let date, date > (newest ?? .distantPast) { newest = date }
                visited += 1
                if visited >= measureFileLimit { incomplete.value = true; break }
            }
        }
        item.size = total
        item.lastModified = newest
        item.activityUnknown = incomplete.value
        return item
    }
}

/// Inspects installer package receipts via `pkgutil`.
enum ReceiptInspector {
    /// Files sampled per package to decide whether anything it installed remains.
    static let sampleSize = 25
    /// Where helper tools and launchd plists end up when a newer installer moves them.
    static let relocationFolders = ["/Library/PrivilegedHelperTools", "/Library/LaunchDaemons", "/Library/LaunchAgents",
                                    (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents")]

    static func receipts() -> [ScannedItem] {
        let list = Shell.run("/usr/sbin/pkgutil", ["--pkgs"], timeout: 30)
        guard list.status == 0 else { return [] }
        let ids = list.output.split(separator: "\n").map(String.init)
            .filter { !$0.lowercased().hasPrefix("com.apple.") }

        let results = LockedArray<ScannedItem>()
        DispatchQueue.concurrentPerform(iterations: ids.count) { index in
            let id = ids[index]
            guard let (receipt, appName) = inspect(id) else { return }
            results.append(ScannedItem(path: (LeftoverLocations.receiptsDirectory as NSString).appendingPathComponent("\(id).plist"),
                                       kind: .packageReceipt, scope: .system, displayNameHint: appName, receipt: receipt))
        }
        return results.values
    }

    private final class LockedArray<Element: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Element] = []
        func append(_ element: Element) { lock.withLock { storage.append(element) } }
        var values: [Element] { lock.withLock { storage } }
    }

    /// Receipt evidence, plus the name of the first `.app` the package installed (for display).
    static func inspect(_ id: String) -> (ReceiptInfo, String?)? {
        let info = Shell.run("/usr/sbin/pkgutil", ["--pkg-info-plist", id], timeout: 10)
        guard info.status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: Data(info.output.utf8), format: nil) as? [String: Any]
        else { return nil }
        let volume = (plist["volume"] as? String) ?? "/"
        let location = (plist["install-location"] as? String) ?? ""
        let base = ((volume as NSString).appendingPathComponent(location) as NSString).standardizingPath

        let files = Shell.run("/usr/sbin/pkgutil", ["--only-files", "--files", id], timeout: 20)
        guard files.status == 0 else { return nil }
        let all = files.output.split(separator: "\n").map(String.init)
        guard !all.isEmpty else { return nil }

        // Evenly spaced sample across the file list.
        let step = max(1, all.count / sampleSize)
        let sample = stride(from: 0, to: all.count, by: step).prefix(sampleSize).map { all[$0] }
        let remaining = sample.filter { FileManager.default.fileExists(atPath: (base as NSString).appendingPathComponent($0)) }.count
        let appName = all.lazy.compactMap { FileSystemScanner.appName(inPath: "/" + $0) }.first

        // Outermost .app bundles the package installed. Self-updating apps replace their inner files, so whether
        // the bundle still exists says more than the sample does.
        var bundles: [String] = []
        for file in all {
            guard let range = file.range(of: ".app/") else { continue }
            let bundle = (base as NSString).appendingPathComponent(String(file[..<range.lowerBound]) + ".app")
            if !bundles.contains(bundle) { bundles.append(bundle) }
        }
        let bundlesRemaining = bundles.filter { FileManager.default.fileExists(atPath: $0) }.count
        let staging = base.contains(".noindex") || base.contains("/Library/Caches/") || base.hasPrefix("/private/var/folders")
            || base.hasPrefix("/var/folders") || base.hasPrefix("/tmp") || base.hasPrefix("/private/tmp")
        let movedElsewhere = all.contains { file in
            let name = (file as NSString).lastPathComponent
            guard CandidateExtractor.isReverseDNS((name as NSString).deletingPathExtension), name.split(separator: ".").count >= 3 else { return false }
            return relocationFolders.contains { FileManager.default.fileExists(atPath: ($0 as NSString).appendingPathComponent(name)) }
        }
        return (ReceiptInfo(packageID: id, filesChecked: sample.count, filesRemaining: remaining, appBundles: bundles,
                            appBundlesRemaining: bundlesRemaining, installedToStagingLocation: staging,
                            componentsFoundElsewhere: movedElsewhere), appName)
    }
}
