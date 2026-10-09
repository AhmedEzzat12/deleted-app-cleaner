import Foundation

/// Groups leftovers into "deleted apps" by owner.
public enum LeftoverGrouper {
    /// Key components that never make a good display name.
    static let genericNameComponents: Set<String> = InstalledAppIndex.genericComponents.union([
        "pkg", "shipit", "savedstate", "mas", "setapp", "privhelper", "privilegedhelper", "helpertool", "updater",
        "widgets", "widget", "shared", "loginhelper", "launchatloginhelper", "installer", "package",
    ])
    /// Components that name an app only together with the vendor ("com.openai.chat" → "Openai Chat").
    static let weakNameComponents: Set<String> = [
        "chat", "browser", "share", "install", "uninstaller", "connect", "old", "cache", "database", "player",
        "receiver", "lite", "pro", "free", "mobile", "sync", "cloud", "drive", "menu", "companion", "manager",
        "settings", "preferences", "service", "server", "setup", "ios", "macapp", "desktopapp", "x",
    ]

    /// Vendors that host many unrelated apps; never merged into one group.
    /// Group for weakly-evidenced items with no known owner: one sidebar row instead of one per folder.
    public static let unattributedID = "unattributed"

    /// Leading words too generic to identify a vendor ("Shared Data", "User Cache").
    static let genericLeadingWords: Set<String> = [
        "shared", "data", "cache", "caches", "user", "users", "temp", "logs", "support", "common", "default", "local",
        "cloud", "sync", "backup", "desktop", "system", "files", "media", "config", "settings", "update", "updates",
        "crash", "reports", "storage", "database", "databases", "cookies", "group", "mac", "macos", "apps", "plugin",
        "plugins", "helper", "service", "services", "agent", "client", "server", "internet", "account", "accounts",
    ]

    static let sharedVendors: Set<String> = ["com.github", "io.github", "com.electron", "org.mozilla", "net.sourceforge", "com.googlecode", "com.company", "com.yourcompany", "com.example"]

    private final class Group {
        let id: String
        /// Lowercased reverse-DNS root, when the group is bundle-based.
        let root: String?
        /// Lowercased vendor, when the group collects everything from a vendor with no installed apps.
        let vendor: String?
        var leftovers: [Leftover] = []
        /// Fixed display name ("Google", "Unattributed") that wins over derived names.
        var title: String?
        init(id: String, root: String?, vendor: String? = nil) {
            self.id = id
            self.root = root
            self.vendor = vendor
        }
    }

    /// - Parameter isVendorGone: returns true for a vendor (`com.macpaw`) with no installed apps. All of that
    ///   vendor's leftovers then form one group, since the whole vendor was uninstalled.
    public static func group(_ leftovers: [Leftover], isVendorGone: (String) -> Bool = { _ in false }) -> [DeletedApp] {
        var groups: [String: Group] = [:]
        var bundleRoots: [String: Group] = [:]  // lowercased root → group

        func add(_ leftover: Leftover, to groupID: String, root: String? = nil, vendor: String? = nil) {
            let group = groups[groupID] ?? Group(id: groupID, root: root, vendor: vendor)
            groups[groupID] = group
            if let root { bundleRoots[root] = group }
            group.leftovers.append(leftover)
        }

        /// Vendor-wide group for `key`, when its vendor is entirely gone.
        func mergeableVendor(_ key: String) -> String? {
            guard let vendor = InstalledAppIndex.vendor(of: key), !sharedVendors.contains(vendor), isVendorGone(vendor) else { return nil }
            return vendor
        }

        /// Existing bundle group whose root is a dotted ancestor of (or equal to) `key` and has ≥ 3 components.
        func bundleGroup(containing key: String) -> Group? {
            let parts = key.split(separator: ".")
            guard parts.count >= 3 else { return bundleRoots[key] }
            for length in 3...parts.count {
                if let group = bundleRoots[parts.prefix(length).joined(separator: ".")] { return group }
            }
            return bundleRoots[key]
        }

        /// Bundle group matched by a plain name (a key component or the group's likely display name).
        func bundleGroup(matchingName name: String) -> Group? {
            let normalized = CandidateExtractor.normalizeName(name)
            guard normalized.count >= 4 else { return nil }
            return bundleRoots.keys.sorted().lazy.compactMap { root -> Group? in
                // Prefix match joins "Slack" to com.tinyspeck.slackmacgap; grouping never decides deletion.
                let components = root.split(separator: ".").dropFirst().map { CandidateExtractor.normalizeName(String($0)) }
                return components.contains { $0 == normalized || $0.hasPrefix(normalized) } ? bundleRoots[root] : nil
            }.first
        }

        let sorted = leftovers.sorted { lhs, rhs in
            // Shorter bundle keys first so they become roots.
            (sortRank(lhs.owner), lhs.owner.displayString.lowercased()) < (sortRank(rhs.owner), rhs.owner.displayString.lowercased())
        }

        for leftover in sorted {
            switch leftover.owner {
            case .bundleID(let id):
                let key = id.lowercased()
                if let vendor = mergeableVendor(key) {
                    add(leftover, to: "vendor:\(vendor)", vendor: vendor)
                    bundleRoots[key] = groups["vendor:\(vendor)"]
                } else if let existing = bundleGroup(containing: key) {
                    existing.leftovers.append(leftover)
                } else {
                    add(leftover, to: "bundle:\(key)", root: key)
                }

            case .name(let name):
                if let existing = bundleGroup(matchingName: name) {
                    existing.leftovers.append(leftover)
                } else {
                    add(leftover, to: "name:\(CandidateExtractor.normalizeName(name))")
                }

            case .teamGroup(let team, let rest):
                let restID = (rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest).lowercased()
                if CandidateExtractor.isReverseDNS(restID), let vendor = mergeableVendor(restID) {
                    add(leftover, to: "vendor:\(vendor)", vendor: vendor)
                } else if CandidateExtractor.isReverseDNS(restID), let existing = bundleGroup(containing: restID) ?? uniqueVendorGroup(restID, bundleRoots) {
                    existing.leftovers.append(leftover)
                } else if let existing = bundleGroup(matchingName: rest) {
                    existing.leftovers.append(leftover)
                } else {
                    add(leftover, to: "team:\(team.uppercased())")
                }
            }
        }

        // Groups whose leftovers name the same app in metadata (e.g. two launch jobs running one missing .app) merge.
        var byHint: [String: Group] = [:]
        for group in groups.values.sorted(by: { $0.id < $1.id }) {
            guard let hint = group.leftovers.lazy.compactMap(\.item.displayNameHint).first?.lowercased() else { continue }
            if let target = byHint[hint] {
                target.leftovers += group.leftovers
                groups[group.id] = nil
            } else {
                byHint[hint] = group
            }
        }

        mergeByVendorWord(&groups)
        collectUnattributed(&groups)

        return groups.values.map(makeDeletedApp).sorted { lhs, rhs in
            // "Unattributed" is a catch-all, not an app: always last.
            if (lhs.id == unattributedID) != (rhs.id == unattributedID) { return rhs.id == unattributedID }
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            if lhs.totalSize != rhs.totalSize { return lhs.totalSize > rhs.totalSize }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static func uniqueVendorGroup(_ key: String, _ roots: [String: Group]) -> Group? {
        guard let vendor = InstalledAppIndex.vendor(of: key) else { return nil }
        let matches = Set(roots.filter { InstalledAppIndex.vendor(of: $0.key) == vendor }.map { ObjectIdentifier($0.value) })
        guard matches.count == 1 else { return nil }
        return roots.first { InstalledAppIndex.vendor(of: $0.key) == vendor }?.value
    }

    /// bundle IDs (by length) before team groups before names.
    private static func sortRank(_ owner: OwnerKey) -> Int {
        switch owner {
        case .bundleID(let id): id.split(separator: ".").count
        case .teamGroup: 100
        case .name: 200
        }
    }

    /// Plain-name groups whose names start with the same vendor word ("google-cloud-tools-java",
    /// "google-heartbeat-storage") merge, into that vendor's bundle group when there is one.
    private static func mergeByVendorWord(_ groups: inout [String: Group]) {
        func isNameOnly(_ group: Group) -> Bool {
            group.leftovers.allSatisfy { if case .name = $0.owner { true } else { false } }
                && !group.leftovers.contains { $0.item.displayNameHint != nil }
        }
        func leadingWord(_ group: Group) -> String? {
            guard case .name(let name) = group.leftovers.first?.owner,
                  let word = InstalledAppIndex.words(name).first, word.count >= 4, !genericLeadingWords.contains(word) else { return nil }
            return word
        }
        // Vendor component of bundle groups: "google" for com.google.Drive.
        var bundleByWord: [String: Group] = [:]
        for group in groups.values.sorted(by: { $0.id < $1.id }) {
            guard let key = group.vendor ?? group.root, let component = key.split(separator: ".").dropFirst().first else { continue }
            let word = CandidateExtractor.normalizeName(String(component))
            if word.count >= 4, bundleByWord[word] == nil { bundleByWord[word] = group }
        }
        var buckets: [String: [Group]] = [:]
        for group in groups.values where isNameOnly(group) {
            if let word = leadingWord(group) { buckets[word, default: []].append(group) }
        }
        for (word, members) in buckets {
            if let target = bundleByWord[word] {
                for member in members { target.leftovers += member.leftovers; groups[member.id] = nil }
            } else if members.count >= 2 {
                let merged = Group(id: "word:\(word)", root: nil)
                merged.title = word.prefix(1).uppercased() + word.dropFirst()
                for member in members { merged.leftovers += member.leftovers; groups[member.id] = nil }
                groups[merged.id] = merged
            }
        }
    }

    /// Single Review items with no known app move into one "Unattributed" group.
    private static func collectUnattributed(_ groups: inout [String: Group]) {
        let loners = groups.values.filter { group in
            group.leftovers.count == 1 && group.leftovers[0].confidence == .low && group.leftovers[0].item.displayNameHint == nil
        }
        guard !loners.isEmpty else { return }
        let bucket = Group(id: unattributedID, root: nil)
        bucket.title = "Unattributed"
        for loner in loners { bucket.leftovers += loner.leftovers; groups[loner.id] = nil }
        groups[bucket.id] = bucket
    }

    private static func makeDeletedApp(_ group: Group) -> DeletedApp {
        let leftovers = group.leftovers.sorted { lhs, rhs in
            let lhsKind = LeftoverKind.allCases.firstIndex(of: lhs.item.kind) ?? 0
            let rhsKind = LeftoverKind.allCases.firstIndex(of: rhs.item.kind) ?? 0
            return (lhsKind, lhs.item.path) < (rhsKind, rhs.item.path)
        }
        var seen = Set<String>()
        let keys = leftovers.map(\.owner.displayString).filter { seen.insert($0.lowercased()).inserted }
        return DeletedApp(id: group.id, displayName: group.title ?? displayName(for: leftovers, root: group.root, vendor: group.vendor),
                          ownerKeys: keys, leftovers: leftovers)
    }

    static func displayName(for leftovers: [Leftover], root: String?, vendor: String? = nil) -> String {
        // 1. Name found in metadata inside a leftover, most common first.
        let hints = leftovers.compactMap(\.item.displayNameHint).filter { !$0.isEmpty }
        if let hint = Dictionary(grouping: hints, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            return hint
        }
        // 2. A plain-name folder (original spelling).
        for leftover in leftovers {
            if case .name(let name) = leftover.owner { return name }
        }
        // 3. Vendor group: the app name if every key agrees on one, else the vendor.
        if let vendor {
            // Keys that are not under another key in the group; one root means one app.
            let keys = Set(leftovers.compactMap { leftover -> String? in
                switch leftover.owner {
                case .bundleID(let id): id
                case .teamGroup(_, let rest): rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest
                case .name: nil
                }
            })
            let lowered = Set(keys.map { $0.lowercased() })
            let roots = keys.filter { key in !lowered.contains { key.lowercased().hasPrefix($0 + ".") } }
            let names = Set(roots.map(nameFromKey))
            return names.count == 1 ? names.first! : nameFromKey(vendor)
        }
        // 4. Best component of the reverse-DNS key.
        let source: String
        if let root {
            source = leftovers.first { $0.owner.displayString.lowercased() == root }?.owner.displayString ?? root
        } else if case .teamGroup(_, let rest) = leftovers.first?.owner {
            source = rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest
        } else {
            source = leftovers.first?.owner.displayString ?? "Unknown"
        }
        return nameFromKey(source)
    }

    /// "com.spotify.client" → "Spotify", "com.microsoft.VSCode" → "VSCode", "com.openai.chat" → "Openai Chat".
    static func nameFromKey(_ key: String) -> String {
        let parts = key.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return capitalized(key) }
        let vendor = CandidateExtractor.tlds.contains(parts[0].lowercased()) ? parts[1] : parts[0]

        func usable(_ part: String) -> Bool {
            let normalized = CandidateExtractor.normalizeName(part)
            return normalized.count >= 3 && !normalized.allSatisfy(\.isNumber) && !genericNameComponents.contains(normalized)
        }
        // The app component (third part) names the app; deeper parts are usually features ("FocusIntents").
        let appComponent = parts.count >= 3 && usable(parts[2]) ? parts[2] : nil
        guard let chosen = appComponent ?? parts.dropFirst().reversed().first(where: usable) else { return capitalized(vendor) }
        if chosen != vendor, weakNameComponents.contains(CandidateExtractor.normalizeName(chosen)) {
            return "\(capitalized(vendor)) \(capitalized(chosen))"
        }
        return capitalized(chosen)
    }

    private static func capitalized(_ part: String) -> String {
        part.contains(where: \.isUppercase) ? part : part.prefix(1).uppercased() + part.dropFirst()
    }
}
