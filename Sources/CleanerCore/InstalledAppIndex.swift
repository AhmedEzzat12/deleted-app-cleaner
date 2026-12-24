import Foundation

public struct InstalledApp: Sendable, Hashable {
    public var bundleID: String
    public var name: String?
    /// Other names the app goes by (file name when it differs from `CFBundleName`, display name).
    public var otherNames: [String]
    public var executableName: String?
    public var teamID: String?
    public var path: String
    /// App group and iCloud container identifiers from the app's entitlements: containers it provably owns.
    public var claimedContainers: [String]

    public init(bundleID: String, name: String?, otherNames: [String] = [], executableName: String? = nil,
                teamID: String? = nil, path: String, claimedContainers: [String] = []) {
        self.bundleID = bundleID
        self.name = name
        self.otherNames = otherNames
        self.executableName = executableName
        self.teamID = teamID
        self.path = path
        self.claimedContainers = claimedContainers
    }
}

/// Everything considered "installed". Deliberately generous: every false "installed" only hides a leftover,
/// while every missed one risks deleting live data.
public struct InstalledAppIndex: Sendable {
    /// Lowercased exact bundle IDs.
    let bundleIDs: Set<String>
    /// Lowercased dotted prefixes (≥ 2 components) of every installed bundle ID, including the full ID.
    let bundleIDPrefixes: Set<String>
    /// Lowercased first two components of every installed bundle ID (`com.google`).
    let vendors: Set<String>
    /// The company part of each vendor (`jetbrains`).
    let vendorWords: Set<String>
    let teamIDs: Set<String>
    /// Normalized whole names, name words, bundle-ID components and extra (CLI/Homebrew) names.
    let nameKeys: Set<String>
    /// Normalized whole app names → original spelling, for exact and prefix lookups.
    let appNames: [String: String]
    /// Lowercased container names claimed by installed apps' entitlements.
    let claimedContainers: Set<String>

    public let appCount: Int
    /// An app being uninstalled. Its exact ID is free even if a companion app sits under it
    /// (`com.googlecode.iterm2.iTermBrowserPlugin`), unless another copy is installed.
    public var releasedID: String?

    /// Shortest app name used for prefix matching; shorter names match too much ("Arc", "Zed").
    static let minimumPrefixLength = 5

    /// Bundle-ID components too generic to identify an app by name.
    static let genericComponents: Set<String> = [
        "com", "org", "net", "app", "apps", "mac", "macos", "osx", "client", "desktop", "helper", "helpers",
        "agent", "application", "main", "inc", "software", "launcher", "service", "daemon", "plugin", "extension",
    ]

    /// - Parameters:
    ///   - extraBundleIDs: running apps, loaded launchd labels, bundled helper tool names.
    ///   - extraNames: command-line tools and Homebrew formula/cask names.
    public init(apps: [InstalledApp], extraBundleIDs: Set<String> = [], extraNames: Set<String> = []) {
        var ids = Set<String>()
        var prefixes = Set<String>()
        var vendors = Set<String>()
        var teams = Set<String>()
        var names = Set<String>()
        var appNames: [String: String] = [:]
        var claimed = Set<String>()

        func addBundleID(_ raw: String) {
            let id = raw.lowercased()
            guard !id.isEmpty else { return }
            ids.insert(id)
            let parts = id.split(separator: ".")
            if parts.count >= 2 {
                vendors.insert(parts.prefix(2).joined(separator: "."))
                for length in 2...parts.count {
                    prefixes.insert(parts.prefix(length).joined(separator: "."))
                }
            }
            for part in parts.dropFirst() {
                let key = CandidateExtractor.normalizeName(String(part))
                if key.count >= 4, !Self.genericComponents.contains(key) { names.insert(key) }
            }
        }

        func addName(_ raw: String?) {
            guard let raw, !raw.isEmpty else { return }
            let whole = CandidateExtractor.normalizeName(raw)
            if whole.count >= 3 { names.insert(whole) }
            for word in Self.words(raw) where word.count >= 3 {
                names.insert(word)
            }
        }

        for app in apps {
            addBundleID(app.bundleID)
            for name in [app.name].compactMap({ $0 }) + app.otherNames {
                let key = CandidateExtractor.normalizeName(name)
                if !key.isEmpty, appNames[key] == nil { appNames[key] = name }
            }
            claimed.formUnion(app.claimedContainers.map { $0.lowercased() })
            addName(app.name)
            app.otherNames.forEach { addName($0) }
            addName(app.executableName)
            if let team = app.teamID, !team.isEmpty { teams.insert(team.uppercased()) }
        }
        extraBundleIDs.forEach(addBundleID)
        extraNames.forEach { addName($0) }

        self.bundleIDs = ids
        self.bundleIDPrefixes = prefixes
        self.vendors = vendors
        self.vendorWords = Set(vendors.compactMap { $0.split(separator: ".").last.map(String.init) })
        self.teamIDs = teams
        self.nameKeys = names
        self.appNames = appNames
        self.claimedContainers = claimed
        self.appCount = apps.count
    }

    /// True when `key` equals an installed ID, is an ancestor of one (`com.foo` for `com.foo.bar`),
    /// or sits under one (`com.foo.bar.ShipIt` for `com.foo.bar`).
    public func isInstalled(bundleID key: String) -> Bool {
        let lowered = key.lowercased()
        if lowered == releasedID?.lowercased(), !bundleIDs.contains(lowered) { return false }
        if bundleIDPrefixes.contains(lowered) { return true }
        let parts = lowered.split(separator: ".")
        guard parts.count > 2 else { return false }
        for length in 2..<parts.count where bundleIDs.contains(parts.prefix(length).joined(separator: ".")) {
            return true
        }
        return false
    }

    public func hasInstalledApps(fromVendorOf key: String) -> Bool {
        guard let vendor = Self.vendor(of: key) else { return false }
        if vendors.contains(vendor) { return true }
        // "jetbrains.iu.261" omits the "com." of com.jetbrains.intellij.
        let first = vendor.split(separator: ".")[0]
        return first.count >= 4 && !CandidateExtractor.tlds.contains(String(first)) && vendorWords.contains(String(first))
    }

    /// `vendor` is the lowercased two-component prefix, e.g. `com.macpaw`.
    public func hasInstalledApps(vendor: String) -> Bool {
        vendors.contains(vendor.lowercased())
    }

    public func hasTeam(_ teamID: String) -> Bool {
        teamIDs.contains(teamID.uppercased())
    }

    /// True when the folder name is a known name, or every word in it is known ("Code - Insiders").
    public func matchesName(_ name: String) -> Bool {
        let whole = CandidateExtractor.normalizeName(name)
        guard whole.count >= 3 else { return true }
        if nameKeys.contains(whole) { return true }
        let words = Self.words(name).filter { $0.count >= 3 }
        return !words.isEmpty && words.allSatisfy(nameKeys.contains)
    }

    /// An installed app whose whole name equals `name` ("Postman" for `Postman.app`).
    public func hasInstalledApp(named name: String) -> Bool {
        appNames[CandidateExtractor.normalizeName(name)] != nil
    }

    /// The installed app whose name `name` starts with ("Zoom.us" for "ZoomChat"), if that name is long enough.
    public func installedApp(prefixing name: String) -> String? {
        let key = CandidateExtractor.normalizeName(name)
        guard key.count > Self.minimumPrefixLength else { return nil }
        return appNames.first { $0.key.count >= Self.minimumPrefixLength && key.hasPrefix($0.key) }?.value
    }

    /// True when an installed app's entitlements name this container (`group.com.foo`, `TEAM.com.foo.shared`).
    public func isClaimedContainer(_ name: String) -> Bool {
        let lowered = name.lowercased()
        if claimedContainers.contains(lowered) { return true }
        // Script folders and containers sometimes drop the `group.` prefix the entitlement carries.
        return claimedContainers.contains("group." + lowered)
    }

    static func vendor(of key: String) -> String? {
        let parts = key.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return nil }
        return parts.prefix(2).joined(separator: ".")
    }

    /// Normalized words split on anything that is not a letter or digit.
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { CandidateExtractor.normalizeName(String($0)) }
            .filter { !$0.isEmpty }
    }
}
