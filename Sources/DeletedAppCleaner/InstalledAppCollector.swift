import CleanerCore
import Foundation
import Security

/// Builds the `InstalledAppIndex` from every "installed" signal (spec §4). Runs off the main thread.
struct InstalledAppCollector: Sendable {
    let home: String
    /// Bundle IDs of running apps, captured on the main actor by the caller.
    let runningBundleIDs: Set<String>
    /// Apps last seen on drives that are unplugged now; they still count as installed.
    var unmountedApps: [SnapshotApp] = []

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
        /// Apps in the Applications folders and on external drives, remembered between scans to notice deletions.
        var snapshot: [SnapshotApp]
        /// Spotlight answered. Without it, apps outside the usual folders may be missing from the index.
        var isComplete: Bool
        /// What the index was built from, for planning uninstalls.
        var apps: [InstalledApp]
        var extraBundleIDs: Set<String>
        var extraNames: Set<String>
        /// Locally built `.app` copies (products and `.xcarchive` apps), excluded from `index`.
        var localBuildPaths: [(path: String, kind: LocalBuild)]
    }

    func collect() -> Collected {
        var topLevelPaths = Set<String>()
        for (root, depth) in appRoots {
            topLevelPaths.formUnion(findApps(in: root, maxDepth: depth))
        }
        let spotlight = spotlightApps()
        topLevelPaths.formUnion(spotlight ?? [])

        // Discover local builds Spotlight skips (hidden `.build` folders, DerivedData, Archives).
        var buildCandidates = findLocalBuildApps()
        var installedPaths = Set<String>()
        for path in topLevelPaths {
            if LocalBuild.classify(path: path, home: home) != nil {
                buildCandidates.insert(path)
            } else {
                installedPaths.insert(path)
            }
        }

        let currentBundle = Bundle.main.bundlePath
        let localBuildPaths: [(path: String, kind: LocalBuild)] = buildCandidates.sorted().compactMap { path in
            guard path != currentBundle, let kind = LocalBuild.classify(path: path, home: home) else { return nil }
            return (path, kind)
        }

        var apps: [InstalledApp] = []
        var snapshot: [SnapshotApp] = []
        var extraIDs = runningBundleIDs
        let applicationFolders = ["/Applications/", (home as NSString).appendingPathComponent("Applications") + "/"]
        // Drop apps nested inside other found apps; the tree walk covers them.
        let roots = installedPaths.filter { path in !installedPaths.contains { path.hasPrefix($0 + "/") } }
        for path in roots.sorted() {
            // System apps too: Apple apps declare containers outside com.apple (Shortcuts: group.is.workflow.my.app).
            let signing = Self.signingInfo(atPath: path)
            let first = apps.count
            readBundleTree(at: path, signing: signing, apps: &apps)
            if apps.count > first, applicationFolders.contains(where: path.hasPrefix) || Self.isOnWritableExternalVolume(path) {
                let app = apps[first]
                snapshot.append(SnapshotApp(bundleID: app.bundleID, name: app.name ?? app.bundleID, path: path,
                                            teamID: signing.teamID, containers: signing.containers))
            }
        }
        extraIDs.formUnion(launchdLabels().subtracting(deadJobLabels()))
        apps += unmountedApps.map {
            InstalledApp(bundleID: $0.bundleID, name: $0.name, teamID: $0.teamID, path: $0.path, claimedContainers: $0.containers ?? [])
        }
        snapshot += unmountedApps

        let names = commandAndPackageNames()
        let index = InstalledAppIndex(apps: apps, extraBundleIDs: extraIDs, extraNames: names)
        return Collected(index: index, snapshot: snapshot, isComplete: spotlight != nil, apps: apps,
                         extraBundleIDs: extraIDs, extraNames: names, localBuildPaths: localBuildPaths)
    }

    // MARK: - App discovery

    /// Finds `.app` bundles inside Xcode DerivedData, Archives, and project `build`/`.build` folders.
    /// Spotlight skips hidden `.build` directories and often excludes `DerivedData`.
    private func findLocalBuildApps() -> Set<String> {
        var found = Set<String>()
        let fm = FileManager.default
        let xcodeRoot = (home as NSString).appendingPathComponent("Library/Developer/Xcode")
        found.formUnion(findApps(in: "\(xcodeRoot)/DerivedData", maxDepth: 6, skipHidden: false))
        found.formUnion(findApps(in: "\(xcodeRoot)/Archives", maxDepth: 5, skipHidden: false))

        let devRoots = ["Developer", "Projects", "Code", "Workspace", "src", "repos"]
            .map { (home as NSString).appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0) }
        let skippedProjectDirs: Set<String> = [
            ".git", "node_modules", "SourcePackages", "Pods", "Carthage", "checkouts", "artifacts", "sparkle-tools",
        ]
        for devRoot in devRoots {
            guard let projects = try? fm.contentsOfDirectory(atPath: devRoot) else { continue }
            for project in projects where !project.hasPrefix(".") && !skippedProjectDirs.contains(project) {
                let projectPath = (devRoot as NSString).appendingPathComponent(project)
                for buildDir in ["build", ".build"] {
                    let candidate = (projectPath as NSString).appendingPathComponent(buildDir)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue {
                        found.formUnion(findApps(in: candidate, maxDepth: 6, skipHidden: false,
                                                 skipDirectories: skippedProjectDirs))
                    }
                }
            }
        }
        return found
    }

    private func findApps(in root: String, maxDepth: Int, skipHidden: Bool = true,
                          skipDirectories: Set<String> = []) -> Set<String> {
        let rootURL = URL(fileURLWithPath: root)
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if skipHidden { options.insert(.skipsHiddenFiles) }
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
            options: options, errorHandler: { _, _ in true }
        ) else { return [] }

        var found = Set<String>()
        for case let url as URL in enumerator {
            let ext = url.pathExtension
            if ext == "app" {
                found.insert(url.path)
                enumerator.skipDescendants()
            } else if ext == "xcarchive" {
                // `.xcarchive` is a package, so `.skipsPackageDescendants` wouldn't descend into it; peek inside Products/Applications.
                let appsDir = url.appendingPathComponent("Products/Applications")
                if let children = try? FileManager.default.contentsOfDirectory(atPath: appsDir.path) {
                    for child in children where child.hasSuffix(".app") {
                        found.insert(appsDir.appendingPathComponent(child).path)
                    }
                }
                enumerator.skipDescendants()
            } else if ext == "framework" || skipDirectories.contains(url.lastPathComponent) || enumerator.level >= maxDepth {
                enumerator.skipDescendants()
            }
        }
        return found
    }

    /// Disk images are read-only and come and go; only real drives are worth remembering.
    private static func isOnWritableExternalVolume(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly == false
    }

    /// `nil` when Spotlight failed or found nothing at all, which on a real Mac means it isn't working.
    private func spotlightApps() -> Set<String>? {
        let result = Shell.run("/usr/bin/mdfind", ["-0", "kMDItemContentType == 'com.apple.application-bundle'"], timeout: 30)
        let paths = Set(result.output.split(separator: "\0").map(String.init).filter { !$0.isEmpty })
        return result.status == 0 && !paths.isEmpty ? paths : nil
    }

    /// Reads a top-level bundle and every bundle nested anywhere inside it (helpers, login items, extensions,
    /// `Contents/Preferences/…app`), plus helper tool and embedded launchd plist names.
    private func readBundleTree(at path: String, signing: SigningInfo, apps: inout [InstalledApp]) {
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
                apps.append(InstalledApp(bundleID: name, name: nil, teamID: teamID, path: url.path))
            } else if (parent == "LaunchAgents" || parent == "LaunchDaemons"), name.hasSuffix(".plist") {
                // Jobs registered via SMAppService live inside the app.
                apps.append(InstalledApp(bundleID: String(name.dropLast(".plist".count)), name: nil, teamID: teamID, path: url.path))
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

    /// Whether an executable carries a valid Developer ID signature. Development certificates and ad-hoc signatures,
    /// which people use for tools they build themselves, don't count.
    static func hasDeveloperIDSignature(atPath path: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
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

    /// Loaded jobs whose program is gone. launchd keeps listing them, and their label must not make the deleted app
    /// that installed them look installed.
    private func deadJobLabels() -> Set<String> {
        var labels = Set<String>()
        for folder in [(home as NSString).appendingPathComponent("Library/LaunchAgents"), "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".plist") {
                guard let job = FileSystemScanner.readLaunchJob(at: "\(folder)/\(file)"), let label = job.label, let program = job.program,
                      !job.programExists, !OrphanMatcher.isUnreliableLocation(program) else { continue }
                labels.insert(label)
            }
        }
        return labels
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
