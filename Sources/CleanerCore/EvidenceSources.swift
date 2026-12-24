import Foundation

/// Positive evidence that an app existed, gathered outside the scanned Library folders.
public struct EvidenceSources: Sendable {
    public var installHistory: InstallHistory
    public var deletionLog: DeletionLog
    public var casks: CaskIndex

    public init(installHistory: InstallHistory = InstallHistory(records: []),
                deletionLog: DeletionLog = DeletionLog(records: []),
                casks: CaskIndex = CaskIndex(entries: [], home: NSHomeDirectory())) {
        self.installHistory = installHistory
        self.deletionLog = deletionLog
        self.casks = casks
    }
}

/// Matches an owner key against identifiers and names recorded elsewhere.
enum OwnerLookup {
    /// `key` equals `id` or sits under it (`com.foo.bar.ShipIt` under `com.foo.bar`). Case-insensitive.
    static func key(_ key: String, isUnder id: String) -> Bool {
        let key = key.lowercased(), id = id.lowercased()
        return key == id || key.hasPrefix(id + ".")
    }

    /// Reverse-DNS identifier an owner key refers to, if any.
    static func identifier(of owner: OwnerKey) -> String? {
        switch owner {
        case .bundleID(let id): id
        case .teamGroup(_, let rest):
            CandidateExtractor.isReverseDNS(rest) ? rest : nil
        case .name: nil
        }
    }

    /// Normalized names an owner key may be known by (≥ 4 characters, to avoid accidental matches).
    static func names(of owner: OwnerKey) -> [String] {
        switch owner {
        case .name(let name):
            [CandidateExtractor.normalizeName(name)].filter { $0.count >= 4 }
        case .bundleID, .teamGroup:
            []
        }
    }
}

// MARK: - Install history

/// One entry of `/Library/Receipts/InstallHistory.plist`.
public struct InstallRecord: Sendable, Hashable, Codable {
    public var displayName: String
    /// Bundle IDs for App Store installs, package IDs for installer packages.
    public var identifiers: [String]
    public var date: Date
    /// `appstoreagent`, `installer`, …
    public var source: String

    public init(displayName: String, identifiers: [String], date: Date, source: String) {
        self.displayName = displayName
        self.identifiers = identifiers
        self.date = date
        self.source = source
    }

    var sourceDescription: String { source == "appstoreagent" ? "from the App Store" : "with an installer" }
}

public struct InstallHistory: Sendable {
    let records: [InstallRecord]

    public init(records: [InstallRecord]) {
        // Newest first, so lookups return the latest install.
        self.records = records.sorted { $0.date > $1.date }
    }

    public func record(for owner: OwnerKey) -> InstallRecord? {
        if let id = OwnerLookup.identifier(of: owner),
           let hit = records.first(where: { $0.identifiers.contains { OwnerLookup.key(id, isUnder: $0) } }) {
            return hit
        }
        for name in OwnerLookup.names(of: owner) {
            if let hit = records.first(where: { CandidateExtractor.normalizeName($0.displayName) == name }) { return hit }
        }
        return nil
    }

    public func record(forPackageID id: String) -> InstallRecord? {
        records.first { $0.identifiers.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }
    }
}

// MARK: - Deletion log

/// A top-level app seen by a previous scan.
public struct SnapshotApp: Sendable, Hashable, Codable {
    public var bundleID: String
    public var name: String
    public var path: String
    /// Signing team and entitled containers: what the app owned, kept so its leftovers can be recognized
    /// after it is gone. Optional so snapshots from older versions still decode.
    public var teamID: String?
    public var containers: [String]?

    public init(bundleID: String, name: String, path: String, teamID: String? = nil, containers: [String]? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.teamID = teamID
        self.containers = containers
    }

    /// Apps last seen on a drive that isn't mounted now. They count as installed: unplugged is not deleted.
    public static func onUnmountedVolumes(_ previous: [SnapshotApp], isMounted: (String) -> Bool) -> [SnapshotApp] {
        previous.filter { app in
            let parts = app.path.split(separator: "/")
            guard parts.count > 2, parts[0] == "Volumes" else { return false }
            return !isMounted("/Volumes/\(parts[1])")
        }
    }
}

/// An app that a previous scan saw installed and a later scan found gone.
public struct DeletedAppRecord: Sendable, Hashable, Codable {
    public var bundleID: String
    public var name: String
    public var path: String
    /// First scan that found it missing.
    public var noticedOn: Date
    public var teamID: String?
    public var containers: [String]?

    public init(bundleID: String, name: String, path: String, noticedOn: Date, teamID: String? = nil, containers: [String]? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.noticedOn = noticedOn
        self.teamID = teamID
        self.containers = containers
    }

    /// The record's app provably owned `item`: one of its entitled containers, or signed by its team.
    func owns(_ item: ScannedItem) -> Bool {
        if let team = teamID?.uppercased() {
            if item.signingTeamID?.uppercased() == team { return true }
            if case .teamGroup(let itemTeam, _)? = CandidateExtractor.ownerKey(for: item), itemTeam.uppercased() == team { return true }
        }
        let owned = Set((containers ?? []).map { $0.lowercased() })
        let name = item.name.lowercased()
        return owned.contains(name) || owned.contains("group." + name)
            || item.declaredOwnerID.map { owned.contains($0.lowercased()) } == true
    }
}

public struct DeletionLog: Sendable, Codable {
    public private(set) var records: [DeletedAppRecord]

    public init(records: [DeletedAppRecord]) {
        self.records = records
    }

    /// The vanished app that owned `item`: by what it owned (containers, team), then by bundle ID or name.
    public func record(for item: ScannedItem, owner: OwnerKey) -> DeletedAppRecord? {
        records.first { $0.owns(item) } ?? record(for: owner)
    }

    public func record(for owner: OwnerKey) -> DeletedAppRecord? {
        if let id = OwnerLookup.identifier(of: owner),
           let hit = records.first(where: { OwnerLookup.key(id, isUnder: $0.bundleID) }) {
            return hit
        }
        for name in OwnerLookup.names(of: owner) {
            if let hit = records.first(where: { CandidateExtractor.normalizeName($0.name) == name }) { return hit }
        }
        return nil
    }

    /// Compares the previous snapshot with what is installed now. Apps that vanished are logged; apps that came
    /// back are dropped from the log. Apps on other volumes are never logged: an unmounted drive is not a deletion.
    ///
    /// An app whose folder still exists is never logged: mid-update its bundle can be briefly unreadable.
    public func updated(previous: [SnapshotApp], index: InstalledAppIndex, now: Date,
                        pathExists: (String) -> Bool = { _ in false }) -> DeletionLog {
        var records = self.records.filter { !index.isInstalled(bundleID: $0.bundleID) && !pathExists($0.path) }
        let known = Set(records.map { $0.bundleID.lowercased() })
        for app in previous where !app.path.hasPrefix("/Volumes/") && !pathExists(app.path) && !index.isInstalled(bundleID: app.bundleID)
            && !known.contains(app.bundleID.lowercased()) {
            records.append(DeletedAppRecord(bundleID: app.bundleID, name: app.name, path: app.path, noticedOn: now,
                                            teamID: app.teamID, containers: app.containers))
        }
        return DeletionLog(records: records)
    }
}

// MARK: - Homebrew cask leftovers

/// Leftover data for one Homebrew cask, trimmed from `formulae.brew.sh/api/cask.json` by
/// `scripts/update-cask-index.swift`.
public struct CaskEntry: Sendable, Hashable, Codable {
    public var token: String
    public var name: String
    /// From `uninstall: quit:`; the app's bundle IDs.
    public var bundleIDs: [String]
    /// `.app` names the cask installs (without extension).
    public var apps: [String]
    /// `zap: trash/delete` and `uninstall: delete` paths, `~`-relative, may contain globs.
    public var paths: [String]
    /// launchd labels from `uninstall`/`zap: launchctl`.
    public var labels: [String]

    /// Whether the cask says which app it installs; without that its installed state can't be checked.
    public var hasIdentity: Bool { !bundleIDs.isEmpty || !apps.isEmpty }

    public init(token: String, name: String, bundleIDs: [String] = [], apps: [String] = [], paths: [String] = [], labels: [String] = []) {
        self.token = token
        self.name = name
        self.bundleIDs = bundleIDs
        self.apps = apps
        self.paths = paths
        self.labels = labels
    }
}

public struct CaskIndex: Sendable {
    let entries: [CaskEntry]
    /// Lowercased parent directory → (lowercased last-component pattern, entry index).
    private let patternsByParent: [String: [(pattern: String, entry: Int)]]
    private let entriesByLabel: [String: [Int]]

    public init(entries: [CaskEntry], home: String) {
        self.entries = entries
        var byParent: [String: [(String, Int)]] = [:]
        var byLabel: [String: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            for raw in entry.paths {
                let path = raw.hasPrefix("~/") ? (home as NSString).appendingPathComponent(String(raw.dropFirst(2))) : raw
                let parent = (path as NSString).deletingLastPathComponent.lowercased()
                let pattern = (path as NSString).lastPathComponent.lowercased()
                // Only item-level patterns in a literal folder, with enough literal text to be specific.
                guard !Self.hasGlob(parent), Self.literalCount(pattern) >= 4 else { continue }
                byParent[parent, default: []].append((pattern, index))
            }
            for label in entry.labels {
                byLabel[label.lowercased(), default: []].append(index)
            }
        }
        self.patternsByParent = byParent
        self.entriesByLabel = byLabel
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// The cask that installs this app, if Homebrew has one.
    public func token(forApp name: String, bundleID: String) -> String? {
        entries.first { $0.apps.contains(name) && ($0.bundleIDs.isEmpty || $0.bundleIDs.contains(bundleID)) }?.token
    }

    /// Casks that list `item` as something they leave behind.
    public func casks(for item: ScannedItem) -> [CaskEntry] {
        var hits = Set<Int>()
        let parent = (item.path as NSString).deletingLastPathComponent.lowercased()
        let name = item.name.lowercased()
        for (pattern, entry) in patternsByParent[parent] ?? [] where fnmatch(pattern, name, 0) == 0 {
            hits.insert(entry)
        }
        if let label = item.launchJob?.label?.lowercased() {
            hits.formUnion(entriesByLabel[label] ?? [])
        }
        return hits.sorted().map { entries[$0] }
    }

    /// A cask counts as installed when any of its bundle IDs or app names is installed.
    public static func isInstalled(_ cask: CaskEntry, index: InstalledAppIndex) -> Bool {
        cask.bundleIDs.contains { index.isInstalled(bundleID: $0) } || cask.apps.contains { index.hasInstalledApp(named: $0) }
    }

    static func hasGlob(_ text: String) -> Bool { text.contains { "*?[".contains($0) } }

    static func literalCount(_ pattern: String) -> Int { pattern.filter { !"*?[]".contains($0) }.count }
}
