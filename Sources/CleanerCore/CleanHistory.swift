import Foundation

/// One item moved to the Trash (or deleted) by a clean.
public struct CleanedItem: Sendable, Hashable, Codable, Identifiable {
    public var originalPath: String
    /// Where it is in the Trash; `nil` when it was deleted permanently or was already gone.
    public var trashPath: String?
    public var size: Int64
    public var appName: String
    public var kind: LeftoverKind
    /// Moved with administrator rights, so restoring needs them too.
    public var usedAdmin: Bool

    public var id: String { originalPath }

    public init(originalPath: String, trashPath: String?, size: Int64, appName: String, kind: LeftoverKind, usedAdmin: Bool) {
        self.originalPath = originalPath
        self.trashPath = trashPath
        self.size = size
        self.appName = appName
        self.kind = kind
        self.usedAdmin = usedAdmin
    }

    /// Restoring moves files, sometimes as root, based on a history file any process of this user could edit. Only
    /// a direct child of the Trash may go back, and only to a place this app cleans.
    public func isRestorable(home: String) -> Bool {
        guard let trashPath, !trashPath.split(separator: "/").contains("..") else { return false }
        return (trashPath as NSString).deletingLastPathComponent == (home as NSString).appendingPathComponent(".Trash")
            && (LeftoverLocations.isDeletable(path: originalPath, home: home)
                || kind == .application && UninstallPlanner.isUninstallable(path: originalPath, bundleID: "", home: home)
                || (kind == .localBuild || kind == .xcodeArchive) && LocalBuild.isDeletable(path: originalPath, kind: kind, home: home))
    }
}

/// Everything one click on Clean did.
public struct CleanRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var date: Date
    public var items: [CleanedItem]

    public init(id: UUID = UUID(), date: Date, items: [CleanedItem]) {
        self.id = id
        self.date = date
        self.items = items
    }

    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    public var appNames: [String] {
        var seen = Set<String>()
        return items.map(\.appName).filter { seen.insert($0).inserted }
    }

    public func restorableItems(home: String) -> [CleanedItem] { items.filter { $0.isRestorable(home: home) } }
}

public struct CleanHistory: Sendable, Hashable, Codable {
    /// Newest first.
    public private(set) var records: [CleanRecord]
    static let limit = 100

    public init(records: [CleanRecord] = []) { self.records = records }

    public mutating func add(_ record: CleanRecord) {
        guard !record.items.isEmpty else { return }
        records.insert(record, at: 0)
        records = Array(records.prefix(Self.limit))
    }

    /// Drops items that went back, and records with nothing left.
    public mutating func markRestored(_ paths: Set<String>, in id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].items.removeAll { paths.contains($0.originalPath) }
        if records[index].items.isEmpty { records.remove(at: index) }
    }
}
