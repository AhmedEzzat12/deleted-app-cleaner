import Foundation

/// The raw results of a scan, kept so an uninstall can be planned without scanning again.
public struct ScanInventory: Sendable {
    public var apps: [InstalledApp]
    public var extraBundleIDs: Set<String>
    public var extraNames: Set<String>
    /// Every entry of every scanned location, orphaned or not.
    public var candidates: [ScannedItem]
    public var safety: SafetyRules
    public var sources: EvidenceSources

    public init(apps: [InstalledApp], extraBundleIDs: Set<String>, extraNames: Set<String>, candidates: [ScannedItem],
                safety: SafetyRules, sources: EvidenceSources) {
        self.apps = apps
        self.extraBundleIDs = extraBundleIDs
        self.extraNames = extraNames
        self.candidates = candidates
        self.safety = safety
        self.sources = sources
    }
}

/// Finds what an installed app would leave behind, by scoring the scan as if the app were already deleted. Anything
/// another installed app owns or shares stays protected by the ordinary rules.
public enum UninstallPlanner {
    public static func matcher(removing app: SnapshotApp, from inventory: ScanInventory, home: String, now: Date) -> OrphanMatcher {
        let id = app.bundleID
        // Homebrew's Caskroom keeps the cask's name around while the app is installed.
        let tokens = Set(inventory.sources.casks.entries
            .filter { $0.bundleIDs.contains(id) || $0.apps.contains(app.name) }.map(\.token))
        // Updaters stage a second copy inside ~/Library (Spotify's PersistentCache); that isn't another install.
        let library = (home as NSString).appendingPathComponent("Library") + "/"
        let staged = inventory.apps.filter { $0.bundleID == id && $0.path.hasPrefix(library) }.map(\.path) + [app.path]
        var index = InstalledAppIndex(
            apps: inventory.apps.filter { other in !staged.contains { other.path == $0 || other.path.hasPrefix($0 + "/") } },
            extraBundleIDs: inventory.extraBundleIDs.filter { !OwnerLookup.key($0, isUnder: id) && !$0.contains(id) },
            extraNames: inventory.extraNames.subtracting(tokens))
        index.releasedID = id
        var sources = inventory.sources
        sources.deletionLog = DeletionLog(records: [
            DeletedAppRecord(bundleID: id, name: app.name, path: app.path, noticedOn: now, teamID: app.teamID, containers: app.containers),
        ])
        return OrphanMatcher(index: index, safety: inventory.safety, sources: sources, now: now)
    }

    /// Leftovers tied to this app specifically, not merely unowned things that happen to be around.
    public static func leftovers(of app: SnapshotApp, in items: [ScannedItem], matcher: OrphanMatcher) -> [Leftover] {
        // Most of the scan has nothing to do with this app; only score what the deletion record ties to it.
        items.filter { item in
            guard let owner = CandidateExtractor.ownerKey(for: item) else { return false }
            return matcher.deletedApp(owning: item, owner: owner) != nil
        }
        .map { projected($0, without: app) }.compactMap(matcher.evaluate)
    }

    /// The item as it will look once the app is gone: jobs running programs inside it are broken, receipts are empty.
    static func projected(_ item: ScannedItem, without app: SnapshotApp) -> ScannedItem {
        var item = item
        if let program = item.launchJob?.program, program.hasPrefix(app.path + "/") {
            item.launchJob?.programExists = false
        }
        if let bundles = item.receipt?.appBundles, bundles.contains(app.path) {
            item.receipt?.appBundlesRemaining -= 1
        }
        return item
    }

    /// Only third-party apps in the Applications folders (or one folder down) may be removed.
    public static func isUninstallable(path: String, bundleID: String, home: String) -> Bool {
        guard path.hasSuffix(".app"), !path.split(separator: "/").contains(".."), !SafetyRules.isAppleIdentifier(bundleID) else { return false }
        return ["/Applications", (home as NSString).appendingPathComponent("Applications")].contains { root in
            guard path.hasPrefix(root + "/") else { return false }
            let parts = path.dropFirst(root.count + 1).split(separator: "/")
            return parts.count <= 2 && !parts.dropLast().contains { $0.hasSuffix(".app") }
        }
    }

    /// Security, device-management and VPN products install services this app deliberately leaves alone.
    public static func needsVendorUninstaller(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return SafetyRules.protectedServiceTokens.contains { id.contains($0) }
    }
}
