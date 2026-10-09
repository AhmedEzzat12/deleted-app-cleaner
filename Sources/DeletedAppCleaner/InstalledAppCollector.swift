import CleanerCore
import Foundation
import Security

/// Builds the `InstalledAppIndex` from every "installed" signal (spec §4). Runs off the main thread.
struct InstalledAppCollector: Sendable {
    let home: String
    /// Bundle IDs of running apps, captured on the main actor by the caller.
    let runningBundleIDs: Set<String>

    /// App folders walked directly, with the maximum depth to descend looking for `.app` bundles.
    private var appRoots: [(String, Int)] {
        [
            ("/Applications", 3),
            ((home as NSString).appendingPathComponent("Applications"), 3),
            ("/System/Applications", 2),
            ("/System/Library/CoreServices", 2),
            ("/Library/Application Support", 4),
            ((home as NSString).appendingPathComponent("Library/Application Support"), 3),
        ]
    }

    private static let bundleExtensions: Set<String> = ["app", "appex", "xpc", "systemextension", "framework", "bundle", "qlgenerator", "mdimporter", "plugin", "prefPane", "saver", "kext", "dext"]
    /// Directories inside a bundle that never contain nested bundles but can hold thousands of files.
    private static let skippedDirectories: Set<String> = ["Resources", "_CodeSignature", "Headers", "Modules", "PrivateHeaders", "node_modules", "_MASReceipt"]

    struct Collected: Sendable {
        var index: InstalledAppIndex
        /// Apps in the Applications folders, remembered between scans to notice deletions.
        var snapshot: [SnapshotApp]
    }

    func collect() -> Collected {
        var topLevelPaths = Set<String>()
        for (root, depth) in appRoots {
            topLevelPaths.formUnion(findApps(in: root, maxDepth: depth))
        }
        topLevelPaths.formUnion(spotlightApps())

        var apps: [InstalledApp] = []
        var snapshot: [SnapshotApp] = []
        var extraIDs = runningBundleIDs
        let applicationFolders = ["/Applications/", (home as NSString).appendingPathComponent("Applications") + "/"]
        // Drop apps nested inside other found apps; the tree walk covers them.
        let roots = topLevelPaths.filter { path in !topLevelPaths.contains { path.hasPrefix($0 + "/") } }
        for path in roots.sorted() {
            // System apps too: Apple apps declare containers outside com.apple (Shortcuts: group.is.workflow.my.app).
            let signing = Self.signingInfo(atPath: path)
            let first = apps.count
            readBundleTree(at: path, signing: signing, apps: &apps, extraIDs: &extraIDs)
            if apps.count > first, applicationFolders.contains(where: path.hasPrefix) {
                let app = apps[first]
                snapshot.append(SnapshotApp(bundleID: app.bundleID, name: app.name ?? app.bundleID, path: path,
                                            teamID: signing.teamID, containers: signing.containers))
            }
        }
        extraIDs.formUnion(launchdLabels())

        let index = InstalledAppIndex(apps: apps, extraBundleIDs: extraIDs, extraNames: commandAndPackageNames())
        return Collected(index: index, snapshot: snapshot)
    }

    // MARK: - App discovery

    private func findApps(in root: String, maxDepth: Int) -> Set<String> {
        let rootURL = URL(fileURLWithPath: root)
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants, .skipsHiddenFiles], errorHandler: { _, _ in true }
        ) else { return [] }

        var found = Set<String>()
        for case let url as URL in enumerator {
            if url.pathExtension == "app" {
                found.insert(url.path)
                enumerator.skipDescendants()
            } else if enumerator.level >= maxDepth {
                enumerator.skipDescendants()
            }
        }
        return found
    }

    private func spotlightApps() -> Set<String> {
        let result = Shell.run("/usr/bin/mdfind", ["-0", "kMDItemContentType == 'com.apple.application-bundle'"], timeout: 30)
        guard result.status == 0 else { return [] }
        return Set(result.output.split(separator: "\0").map(String.init).filter { !$0.isEmpty })
    }

    /// Reads a top-level bundle and every bundle nested anywhere inside it (helpers, login items, extensions,
    /// `Contents/Preferences/…app`), plus helper tool and embedded launchd plist names.
    private func readBundleTree(at path: String, signing: SigningInfo, apps: inout [InstalledApp], extraIDs: inout Set<String>) {
        let teamID = signing.teamID
        if var app = Self.readBundle(at: path, teamID: teamID) {
            app.claimedContainers = signing.containers
            apps.append(app)
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let parent = url.deletingLastPathComponent().lastPathComponent
            if Self.skippedDirectories.contains(name) || name.hasSuffix(".lproj") || enumerator.level > 12 {
                enumerator.skipDescendants()
                continue
            }
            if Self.bundleExtensions.contains(url.pathExtension) {
                if let nested = Self.readBundle(at: url.path, teamID: teamID) { apps.append(nested) }
            } else if parent == "LaunchServices" || (parent == "Helpers" && !name.contains(".")) {
                // Privileged helper tools are plain executables named after their bundle ID.
                extraIDs.insert(name)
            } else if (parent == "LaunchAgents" || parent == "LaunchDaemons"), name.hasSuffix(".plist") {
                // Jobs registered via SMAppService live inside the app.
                extraIDs.insert(String(name.dropLast(".plist".count)))
            }
        }
    }

    static func readBundle(at path: String, teamID: String?) -> InstalledApp? {
        let candidates = ["Contents/Info.plist", "Info.plist", "Resources/Info.plist", "Versions/Current/Resources/Info.plist", "WrappedBundle/Info.plist"]
        for relative in candidates {
            let plistPath = (path as NSString).appendingPathComponent(relative)
            guard let info = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
                  let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { continue }
            let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let others = [info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String].compactMap { $0 }
            return InstalledApp(bundleID: bundleID, name: fileName, otherNames: others.filter { $0 != fileName },
                                executableName: info["CFBundleExecutable"] as? String, teamID: teamID, path: path)
        }
        return nil
    }

    struct SigningInfo: Sendable {
        var teamID: String?
        /// App groups and iCloud containers the app is entitled to: containers it provably owns.
        var containers: [String] = []
    }

    /// Team ID and container entitlements from the code signature (bundles or plain executables).
    static func signingInfo(atPath path: String) -> SigningInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return SigningInfo() }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return SigningInfo() }
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        let containers = ["com.apple.security.application-groups", "com.apple.developer.icloud-container-identifiers",
                          "com.apple.developer.ubiquity-container-identifiers"]
            .flatMap { entitlements[$0] as? [String] ?? [] }
        return SigningInfo(teamID: dict[kSecCodeInfoTeamIdentifier as String] as? String, containers: containers)
    }

    static func teamID(atPath path: String) -> String? {
        signingInfo(atPath: path).teamID
    }

    // MARK: - Other signals

    /// Labels of launchd jobs loaded in the user's domain (`PID  Status  Label`).
    private func launchdLabels() -> Set<String> {
        let result = Shell.run("/bin/launchctl", ["list"], timeout: 10)
        guard result.status == 0 else { return [] }
        return Set(result.output.split(separator: "\n").dropFirst().compactMap { line in
            line.split(separator: "\t").last.map(String.init)
        })
    }

    /// Command-line tools and Homebrew packages: they create Library folders too.
    private func commandAndPackageNames() -> Set<String> {
        var directories = [
            "/usr/bin", "/usr/sbin", "/usr/local/bin", "/usr/local/sbin", "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/opt/homebrew/Cellar", "/opt/homebrew/Caskroom", "/usr/local/Cellar", "/usr/local/Caskroom",
            "/opt/local/bin",
        ]
        for sub in [".local/bin", ".cargo/bin", "go/bin", ".bun/bin", ".deno/bin", ".npm-global/bin", ".volta/bin"] {
            directories.append((home as NSString).appendingPathComponent(sub))
        }
        if let paths = try? String(contentsOfFile: "/etc/paths", encoding: .utf8) {
            directories += paths.split(separator: "\n").map(String.init)
        }
        directories += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)

        var names = Set<String>()
        for dir in Set(directories) {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where !entry.hasPrefix(".") {
                names.insert(entry)
            }
        }
        return names
    }
}
