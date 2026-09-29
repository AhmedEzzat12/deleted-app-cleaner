import Foundation

/// One directory whose direct children are leftover candidates.
public struct LeftoverLocation: Sendable, Hashable {
    public var kind: LeftoverKind
    public var scope: Scope
    public var path: String
    /// When set, only children with one of these extensions are considered (e.g. `plist`).
    public var requiredExtensions: Set<String>?
    /// When true, only files (not directories) are considered.
    public var filesOnly: Bool

    public init(kind: LeftoverKind, scope: Scope, path: String, requiredExtensions: Set<String>? = nil, filesOnly: Bool = false) {
        self.kind = kind
        self.scope = scope
        self.path = path
        self.requiredExtensions = requiredExtensions
        self.filesOnly = filesOnly
    }
}

public enum LeftoverLocations {
    /// Package receipts are enumerated through `pkgutil`, not a directory listing; this is their home for path checks.
    public static let receiptsDirectory = "/private/var/db/receipts"

    public static func all(home: String) -> [LeftoverLocation] {
        let lib = (home as NSString).appendingPathComponent("Library")
        func user(_ kind: LeftoverKind, _ sub: String, ext: Set<String>? = nil, filesOnly: Bool = false) -> LeftoverLocation {
            LeftoverLocation(kind: kind, scope: .user, path: (lib as NSString).appendingPathComponent(sub), requiredExtensions: ext, filesOnly: filesOnly)
        }
        func system(_ kind: LeftoverKind, _ path: String, ext: Set<String>? = nil, filesOnly: Bool = false) -> LeftoverLocation {
            LeftoverLocation(kind: kind, scope: .system, path: path, requiredExtensions: ext, filesOnly: filesOnly)
        }
        return [
            user(.applicationSupport, "Application Support"),
            user(.caches, "Caches"),
            user(.logs, "Logs"),
            user(.preferences, "Preferences", ext: ["plist"], filesOnly: true),
            user(.preferences, "Preferences/ByHost", ext: ["plist"], filesOnly: true),
            user(.containers, "Containers"),
            user(.groupContainers, "Group Containers"),
            user(.applicationScripts, "Application Scripts"),
            user(.savedState, "Saved Application State", ext: ["savedState"]),
            user(.httpStorages, "HTTPStorages"),
            user(.webKit, "WebKit"),
            user(.cookies, "Cookies", ext: ["binarycookies"], filesOnly: true),
            user(.launchAgent, "LaunchAgents", ext: ["plist"], filesOnly: true),
            user(.crashReport, "Logs/DiagnosticReports", ext: ["ips", "crash", "diag", "hang", "spin"], filesOnly: true),
            system(.applicationSupport, "/Library/Application Support"),
            system(.caches, "/Library/Caches"),
            system(.logs, "/Library/Logs"),
            system(.preferences, "/Library/Preferences", ext: ["plist"], filesOnly: true),
            system(.launchAgent, "/Library/LaunchAgents", ext: ["plist"], filesOnly: true),
            system(.launchDaemon, "/Library/LaunchDaemons", ext: ["plist"], filesOnly: true),
            system(.privilegedHelper, "/Library/PrivilegedHelperTools"),
        ]
    }

    /// True when `path` is a direct child of a catalog location (or a receipt). Deletion refuses anything else.
    public static func isDeletable(path: String, home: String) -> Bool {
        // Deletion acts on the raw path, so refuse anything that only validates after normalization.
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(".."), !components.contains(".") else { return false }
        let standardized = (path as NSString).standardizingPath
        let parent = (standardized as NSString).deletingLastPathComponent
        let name = (standardized as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        // standardizingPath drops a leading /private when the path exists, so compare standardized forms.
        if parent == receiptsDirectory || parent == (receiptsDirectory as NSString).standardizingPath { return true }
        return all(home: home).contains { ($0.path as NSString).standardizingPath == parent }
    }
}
