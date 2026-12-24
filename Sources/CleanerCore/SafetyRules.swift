import Foundation

/// Hard exclusions: items matching these are never shown, whatever the matcher would say.
public struct SafetyRules: Sendable {
    /// Owner keys (display strings, compared case-insensitively) the user chose to always ignore.
    public var ignoredKeys: Set<String>
    /// Normalized names of everything on the sealed system volume (frameworks, daemons, tools, launchd jobs),
    /// harvested per macOS build. Plain-name folders in this set belong to macOS.
    public var systemVocabulary: Set<String>

    public init(ignoredKeys: Set<String> = [], systemVocabulary: Set<String> = []) {
        self.ignoredKeys = Set(ignoredKeys.map { $0.lowercased() })
        self.systemVocabulary = systemVocabulary
    }

    /// Device-management, endpoint-security and VPN products. Their services can look orphaned while still
    /// protecting or connecting the Mac, and only the vendor's own uninstaller removes them properly.
    static let protectedServiceTokens = [
        "jamf", "kandji", "mosyle", "intune", "crowdstrike", "sentinelone", "carbonblack", "paloaltonetworks", "sophos",
        "eset", "malwarebytes", "kaspersky", "bitdefender", "santa", "littlesnitch", "objective-see", "anyconnect",
        "secureclient", "globalprotect", "tailscale", "wireguard", "mullvad", "nordvpn", "protonvpn", "expressvpn",
        "zscaler", "netskope", "warp", "perimeter81",
    ]

    /// Password managers, authenticators, key stores and wallets.
    static let sensitiveTokens = [
        "1password", "onepassword", "agilebits", "bitwarden", "lastpass", "keepass", "dashlane", "enpass", "authy", "yubico",
        "gnupg", "gpgtools", "keychain", "strongbox", "ledgerlive", "ledger-live", "metamask", "electrum", "exodus",
    ]

    public func isSensitive(_ item: ScannedItem, owner: OwnerKey) -> Bool {
        let key = owner.displayString.lowercased()
        return Self.sensitiveTokens.contains { key.contains($0) }
    }

    static func isProtectedService(_ item: ScannedItem, owner: OwnerKey) -> Bool {
        guard item.kind.isBackgroundService else { return false }
        let key = owner.displayString.lowercased()
        return protectedServiceTokens.contains { key.contains($0) } || key.split(separator: ".").contains("mdm")
    }

    /// macOS system folders that look like app data but belong to the OS (normalized names).
    static let systemNames: Set<String> = [
        "addressbook", "animoji", "callhistorydb", "callhistorytransactions", "clouddocs", "cloudkit",
        "crashreporter", "dock", "dmd", "familycircle", "fileprovider", "icdd", "icloud", "knowledge",
        "mobilesync", "networkserviceproxy", "quicklook", "syncservices", "accounts", "appstore", "bluetooth",
        "configurationprofiles", "contacts", "coreparsec", "siri", "spotlight", "diagnosticreports",
        "sharedfilelist", "applicationsupport", "caches", "logs", "preferences", "byhost", "containers",
        "retired", "coreduet", "identityservices", "homekit", "metadata", "privacypreservingmeasurement",
        "askpermission", "biome", "coresimulator", "developer", "installer", "mobiledevice", "apple",
        "audio", "colorsync", "compositionkit", "keychains", "launchdaemons", "launchagents", "managedpreferences",
        "printers", "security", "systemmigration", "updates", "cfnetwork", "nsurlsessiond", "familysettings",
        "geoservices", "gamekit", "passkit", "photos", "webkit", "safari", "mail", "messages", "trial",
        "diagnostics", "powerlog", "com", "dsstore", "localized",
        "sharedimagecache", "ilifemediabrowser", "walletavailabilitychecktool", "installertelemetry", "siritts",
        "trickplay", "lkdcsetup", "tvappbag", "shared", "chromecrashpadhandler", "crashpad", "fontregistry",
        "screensaver", "wallpaper", "texttospeech", "speech", "voices", "assistant", "homeenergyd",
        "desktoppictures", "avatarcacheindex", "guest", "defaultstoreshm", "defaultstorewal", "defaultstore",
    ]

    /// Normalized name prefixes that belong to macOS (`PFSceneTaxonomyData_99.index`).
    static let systemNamePrefixes = ["pfscene", "comapple", "apple", "siri", "icloud", "coreml", "photos"]

    /// Reverse-DNS prefixes that are not apps: macOS components shipped outside `com.apple`, and third-party SDKs
    /// that name their storage after the library rather than the app embedding it (the owner is unknowable).
    static let nonAppIDPrefixes = [
        "org.cups.", "org.swift.", "org.python.", "org.openssh.", "org.ntp.", "org.postfix.", "org.x.",
        "com.amplitude.", "com.segment.", "com.bugsnag.", "com.plausiblelabs.", "com.revenuecat.", "io.branch",
        "org.jcef.", "com.crashlytics", "io.sentry.", "com.firebase.", "com.google.firebase", "com.mixpanel.",
        "com.appsflyer.", "com.telemetrydeck", "net.hockeyapp.", "com.microsoft.appcenter", "io.realm.", "org.sparkle-project.",
        "com.qtproject", "com.jetbrains.jbr.", "com.heapanalytics.", "com.newrelic.", "com.datadoghq.",
        "com.onesignal.", "com.braze.", "com.intercom.", "com.adjust.", "com.launchdarkly.", "io.embrace.",
    ]

    /// Caches and support folders created by developer tools that are not `.app` bundles (normalized names).
    static let toolNames: Set<String> = [
        "homebrew", "pip", "pipenv", "pypoetry", "nodegyp", "gobuild", "yarn", "npm", "pnpm", "msplaywright",
        "cypress", "electron", "electronbuilder", "typescript", "deno", "bun", "cargo", "rustup", "gradle",
        "maven", "cocoapods", "carthage", "swiftpm", "orgswiftswiftpm", "jetbrainstoolbox", "vscodecpptools",
        "puppeteer", "prisma", "turbo", "huggingface", "torch", "uv", "ruff", "mypy", "pylint", "black",
        "jupyter", "ipython", "matplotlib", "fontconfig", "gcloud", "awscli", "azure", "terraform", "helm",
        "kube", "docker", "colima", "lima", "ollama", "claude", "codex",
    ]

    public func isExcluded(_ item: ScannedItem, owner: OwnerKey) -> Bool {
        if item.isSymlink || Self.isProtectedService(item, owner: owner) { return true }
        if item.name.hasPrefix(".") { return true }
        if ignoredKeys.contains(owner.displayString.lowercased()) { return true }

        switch owner {
        case .bundleID(let id):
            return Self.isAppleIdentifier(id) || Self.isNonAppIdentifier(id)
        case .teamGroup(_, let rest):
            return Self.isAppleIdentifier(rest) || Self.isNonAppIdentifier(rest)
        case .name(let name):
            let normalized = CandidateExtractor.normalizeName(name)
            return Self.isNonAppIdentifier(name)
                || systemVocabulary.contains(normalized)
                || Self.systemNames.contains(normalized)
                || Self.toolNames.contains(normalized)
                || Self.systemNamePrefixes.contains { normalized.hasPrefix($0) }
        }
    }

    static func isNonAppIdentifier(_ id: String) -> Bool {
        let lowered = id.lowercased()
        return nonAppIDPrefixes.contains { lowered.hasPrefix($0) || lowered == $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
    }

    static func isAppleIdentifier(_ id: String) -> Bool {
        // Covers com.apple.x, group.com.apple.x, systemgroup.com.apple.x, groups.com.apple.x.
        // Also Apple's own developer apps (`developer.apple.wwdc`).
        let lowered = id.lowercased()
        return lowered == "com.apple" || lowered.hasPrefix("com.apple.") || lowered.hasPrefix("apple.")
            || lowered.contains(".com.apple.") || lowered.hasSuffix(".com.apple")
            || lowered.hasPrefix("developer.apple.") || lowered.contains(".developer.apple.")
    }
}
