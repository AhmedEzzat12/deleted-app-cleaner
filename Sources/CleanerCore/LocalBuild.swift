import Foundation

/// Recognizes app copies produced by building a project on this Mac, from where they are.
public enum LocalBuild: Sendable, Hashable {
    /// Rebuilding recreates it: Xcode products, `.build`, `build/Foo.app`.
    case product
    /// An `.xcarchive` holds the exact shipped binary and its debug symbols, which a rebuild can't recreate.
    case archive

    static let buildFolders: Set<String> = ["build", ".build", "DerivedData"]
    /// Tools and dependencies that sit in build folders but aren't the project's own apps.
    static let dependencyFolders: Set<String> = ["node_modules", "SourcePackages", "Pods", "Carthage", "checkouts", "artifacts", "sparkle-tools"]

    /// `nil` for anything that isn't clearly a build: installed apps, dependencies, apps nested in other bundles.
    public static func classify(path: String, home: String) -> LocalBuild? {
        guard path.hasPrefix(home + "/"), path.hasSuffix(".app") else { return nil }
        let components = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        let folders = Array(components.dropLast())
        guard !components.contains(".."), !components.contains("."),
              !folders.contains(where: dependencyFolders.contains),
              !folders.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") }) else { return nil }
        if folders.contains(where: { $0.hasSuffix(".xcarchive") }) { return .archive }
        return folders.contains(where: buildFolders.contains) ? .product : nil
    }

    /// For an app inside an `.xcarchive`, returns the `.xcarchive` bundle path itself.
    public static func archiveBundlePath(for path: String, home: String) -> String? {
        guard classify(path: path, home: home) == .archive else { return nil }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".xcarchive") }) else { return nil }
        return home + "/" + parts[...index].joined(separator: "/")
    }

    /// The per-build derived-data/output folder enclosing a `.product` copy (e.g. `DerivedData/Foo-abc`,
    /// `build/dd`, `.build/xcode-mac-store`), when removing it frees intermediate artifacts without touching
    /// sibling archives or the project root. Returns `nil` for standalone `build/Foo.app` copies.
    public static func buildFolder(for path: String, home: String) -> String? {
        guard classify(path: path, home: home) == .product else { return nil }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        // Find the `Build/Products` segment produced by xcodebuild / Xcode DerivedData.
        guard parts.count >= 4 else { return nil }
        var buildProductsIndex: Int?
        for i in 1..<(parts.count - 2) where parts[i] == "Build" && parts[i + 1] == "Products" {
            buildProductsIndex = i
            break
        }
        guard let idx = buildProductsIndex, idx >= 2 else { return nil }
        let folderParts = Array(parts[..<idx])
        // Must sit inside (or be) a build folder, never the shared DerivedData root or a top-level home folder.
        guard folderParts.contains(where: buildFolders.contains),
              folderParts.count >= 3,
              folderParts != ["Library", "Developer", "Xcode", "DerivedData"],
              !folderParts.contains(where: dependencyFolders.contains) else { return nil }
        return home + "/" + folderParts.joined(separator: "/")
    }

    /// Validates a path before deletion or restore of a local build item.
    public static func isDeletable(path: String, kind: LeftoverKind, home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let parts = path.dropFirst(home.count + 1).split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."),
              !parts.contains(where: dependencyFolders.contains) else { return false }
        switch kind {
        case .localBuild:
            if classify(path: path, home: home) == .product { return true }
            // Also allow enclosing derived-data/build folders (validated structurally).
            guard parts.count >= 3,
                  parts != ["Library", "Developer", "Xcode", "DerivedData"],
                  !parts.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") || $0.hasSuffix(".xcarchive") }),
                  parts.contains(where: buildFolders.contains) else { return false }
            return true
        case .xcodeArchive:
            return path.hasSuffix(".xcarchive") && !parts.dropLast().contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") })
        default:
            return false
        }
    }
}

/// One locally built app copy (or archive) discovered on disk, with optional enclosing build folder.
public struct LocalBuildCopy: Sendable, Hashable, Identifiable {
    public var bundleID: String
    public var name: String
    public var kind: LocalBuild
    /// The `.app` bundle (for `.product`) or `.xcarchive` bundle (for `.archive`).
    public var item: ScannedItem
    /// Enclosing derived-data / build-output folder (for `.product` under `Build/Products`), when safe to remove.
    public var buildFolderItem: ScannedItem?
    public var teamID: String?
    public var containers: [String]

    public var id: String { item.path }

    public init(bundleID: String, name: String, kind: LocalBuild, item: ScannedItem, buildFolderItem: ScannedItem? = nil,
                teamID: String? = nil, containers: [String] = []) {
        self.bundleID = bundleID
        self.name = name
        self.kind = kind
        self.item = item
        self.buildFolderItem = buildFolderItem
        self.teamID = teamID
        self.containers = containers
    }
}

/// All local builds (and, if no real copy is installed, orphaned Library data) for one app.
public struct LocalBuildGroup: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var bundleID: String
    /// All distinct bundle IDs merged into this group (e.g. debug/release variants or test runners sharing a build folder).
    public var bundleIDs: [String]
    public var hasInstalledCopy: Bool
    public var copies: [LocalBuildCopy]
    /// Library data left behind by test builds. Always empty when a real copy of the app is installed.
    public var appData: [Leftover]

    public init(id: String, displayName: String, bundleID: String, bundleIDs: [String]? = nil,
                hasInstalledCopy: Bool, copies: [LocalBuildCopy], appData: [Leftover] = []) {
        self.id = id
        self.displayName = displayName
        self.bundleID = bundleID
        self.bundleIDs = bundleIDs ?? [bundleID]
        self.hasInstalledCopy = hasInstalledCopy
        self.copies = copies
        self.appData = appData
    }

    /// Converts this group into a `DeletedApp` for display and cleaning, either targeting `.app` bundles
    /// or their enclosing build folders (deduplicated when multiple apps share one build folder).
    public func asDeletedApp(includeBuildFolders: Bool) -> DeletedApp {
        var leftovers: [Leftover] = []
        var seenFolders = Set<String>()
        var folderApps: [String: [String]] = [:]
        var folderItems: [String: ScannedItem] = [:]

        if includeBuildFolders {
            for copy in copies where copy.kind == .product {
                if let folder = copy.buildFolderItem {
                    folderItems[folder.path] = folder
                    folderApps[folder.path, default: []].append(copy.item.name)
                }
            }
        }

        for copy in copies {
            switch copy.kind {
            case .product:
                if includeBuildFolders, let folder = copy.buildFolderItem {
                    guard seenFolders.insert(folder.path).inserted else { continue }
                    let names = Array(Set(folderApps[folder.path] ?? [copy.item.name])).sorted().joined(separator: ", ")
                    let reason = "Build folder containing \(names) — rebuilding recreates it (next build will be slower)"
                    leftovers.append(Leftover(item: folderItems[folder.path] ?? folder, owner: .bundleID(bundleID),
                                              confidence: .high, reason: reason))
                } else {
                    let reason = "Locally built app copy — rebuilding recreates it"
                    leftovers.append(Leftover(item: copy.item, owner: .bundleID(copy.bundleID),
                                              confidence: .high, reason: reason))
                }
            case .archive:
                // Archives are never pre-selected: rebuilding can't recreate the shipped binary or dSYMs.
                let reason = "Xcode archive — holds the exact shipped binary and crash symbols (rebuilding can't recreate it)"
                leftovers.append(Leftover(item: copy.item, owner: .bundleID(copy.bundleID),
                                          confidence: .medium, reason: reason))
            }
        }

        leftovers += appData
        leftovers.sort { lhs, rhs in
            let lhsRank = LeftoverKind.allCases.firstIndex(of: lhs.item.kind) ?? 0
            let rhsRank = LeftoverKind.allCases.firstIndex(of: rhs.item.kind) ?? 0
            return (lhsRank, lhs.item.path) < (rhsRank, rhs.item.path)
        }
        return DeletedApp(id: id, displayName: displayName, ownerKeys: bundleIDs, leftovers: leftovers)
    }
}

public enum LocalBuildGrouper {
    static func isTestRunner(_ copy: LocalBuildCopy) -> Bool {
        copy.name.hasSuffix("UITests-Runner") || copy.name.hasSuffix("Tests-Runner")
            || copy.bundleID.lowercased().hasSuffix(".xctrunner")
    }

    /// Groups local build copies by bundle ID and merges copies that share an enclosing build folder
    /// (e.g. debug/release bundle ID variants or UITests-Runner apps), so no build folder is ever duplicated.
    public static func group(_ copies: [LocalBuildCopy], isInstalled: (String) -> Bool,
                             installedName: (String) -> String? = { _ in nil },
                             appData: (LocalBuildGroup) -> [Leftover] = { _ in [] }) -> [LocalBuildGroup] {
        guard !copies.isEmpty else { return [] }
        // Union-find over copy indices: connect copies with the same bundle ID or the same build folder.
        var parent = Array(copies.indices)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        var firstByBundleID: [String: Int] = [:]
        var firstByFolder: [String: Int] = [:]
        for (i, copy) in copies.enumerated() {
            let idKey = copy.bundleID.lowercased()
            if let existing = firstByBundleID[idKey] { union(existing, i) } else { firstByBundleID[idKey] = i }
            if let folder = copy.buildFolderItem?.path {
                if let existing = firstByFolder[folder] { union(existing, i) } else { firstByFolder[folder] = i }
            }
        }

        let buckets = Dictionary(grouping: copies.indices, by: find)
        return buckets.values.map { indices in
            let groupCopies = indices.map { copies[$0] }.sorted {
                ($0.item.lastModified ?? .distantPast) > ($1.item.lastModified ?? .distantPast)
            }
            let nonRunners = groupCopies.filter { !isTestRunner($0) }
            let primary = nonRunners.first ?? groupCopies[0]
            var seenIDs = Set<String>()
            let allBundleIDs = (nonRunners + groupCopies).map(\.bundleID).filter { seenIDs.insert($0.lowercased()).inserted }
            let installed = allBundleIDs.contains(where: isInstalled)
            let name = allBundleIDs.compactMap(installedName).first ?? primary.name
            var group = LocalBuildGroup(id: "localbuild:\(primary.bundleID.lowercased())", displayName: name,
                                        bundleID: primary.bundleID, bundleIDs: allBundleIDs,
                                        hasInstalledCopy: installed, copies: groupCopies)
            if !installed {
                group.appData = appData(group)
            }
            return group
        }.sorted { lhs, rhs in
            let lhsSize = lhs.copies.reduce(0) { $0 + ($1.item.size ?? 0) } + lhs.appData.reduce(0) { $0 + ($1.item.size ?? 0) }
            let rhsSize = rhs.copies.reduce(0) { $0 + ($1.item.size ?? 0) } + rhs.appData.reduce(0) { $0 + ($1.item.size ?? 0) }
            if lhsSize != rhsSize { return lhsSize > rhsSize }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }
}
