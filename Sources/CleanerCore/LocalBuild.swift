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
        let folders = path.dropFirst(home.count + 1).split(separator: "/").dropLast().map(String.init)
        guard !folders.contains(".."), !folders.contains(where: dependencyFolders.contains),
              !folders.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") }) else { return nil }
        if folders.contains(where: { $0.hasSuffix(".xcarchive") }) { return .archive }
        return folders.contains(where: buildFolders.contains) ? .product : nil
    }
}
