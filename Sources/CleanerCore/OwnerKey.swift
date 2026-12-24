import Foundation

/// Who a leftover belongs to, as derived from its file or folder name.
public enum OwnerKey: Sendable, Hashable {
    /// Reverse-DNS identifier, original case preserved (`com.spotify.client`).
    case bundleID(String)
    /// Group container named after a signing team (`UBF8T346G9.Office`).
    case teamGroup(teamID: String, rest: String)
    /// Plain folder/file name (`Spotify`), original form preserved for display.
    case name(String)

    public var displayString: String {
        switch self {
        case .bundleID(let id): id
        case .teamGroup(let team, let rest): "\(team).\(rest)"
        case .name(let name): name
        }
    }
}

public enum CandidateExtractor {
    /// Suffixes removed before interpreting a name. Order matters: longest/most specific first.
    static let strippedSuffixes = [".savedState", ".binarycookies", ".localized", ".plist", ".bom", ".sqlite", ".log"]

    /// Kinds whose entries may be named `TEAMID.x` or `group.x` (sandbox containers and their script folders).
    static let containerLikeKinds: Set<LeftoverKind> = [.groupContainers, .applicationScripts, .containers]

    /// Top-level domains that make a two-component name (`com.foo`) count as reverse-DNS.
    static let tlds: Set<String> = [
        "com", "org", "net", "io", "co", "app", "dev", "de", "uk", "us", "ru", "jp", "fr", "me", "tv", "ch",
        "nl", "se", "cc", "ai", "info", "edu", "gov", "at", "be", "ca", "cn", "cz", "dk", "es", "fi", "it",
        "kr", "no", "pl", "pt", "sh", "so", "to", "eu", "is", "ly",
    ]

    /// Derives the owner key for a scanned item, or `nil` when the name carries no usable owner.
    public static func ownerKey(for item: ScannedItem) -> OwnerKey? {
        if item.kind == .packageReceipt, let receipt = item.receipt {
            return classify(receipt.packageID)
        }
        if item.kind.isLaunchJob, let label = item.launchJob?.label, !label.isEmpty {
            return classify(label)
        }
        if let declared = item.declaredOwnerID, !declared.isEmpty {
            return ownerKey(forName: declared, kind: item.kind)
        }
        // Containers named by UUID only reveal their owner through metadata; without it, don't guess.
        if containerLikeKinds.contains(item.kind), isUUID(item.name) { return nil }
        return ownerKey(forName: item.name, kind: item.kind)
    }

    public static func ownerKey(forName rawName: String, kind: LeftoverKind) -> OwnerKey? {
        guard !rawName.hasPrefix("."), !rawName.isEmpty else { return nil }
        var name = rawName

        if kind == .crashReport {
            guard let prefix = crashReportAppName(name) else { return nil }
            name = prefix
        }

        // Rotated logs: "warp.log.old.0", "app.log.1" → "warp", "app".
        if kind == .logs, let range = name.range(of: ".log", options: .backwards), range.lowerBound > name.startIndex {
            name = String(name[..<range.lowerBound])
        }

        // Plug-ins are "<name or ID>.<bundle type>".
        if kind == .plugIn { name = (name as NSString).deletingPathExtension }

        for suffix in strippedSuffixes where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }

        // ByHost preferences: com.foo.bar.<hardware UUID>.plist
        if kind == .preferences {
            name = stripTrailingHostIdentifier(name)
        }

        // Team-prefixed and group-prefixed names appear in containers, script folders and App Group preference suites.
        if let team = teamPrefix(of: name) {
            let rest = String(name.dropFirst(team.count).drop { $0 == "." })
            guard !rest.isEmpty else { return nil }
            return .teamGroup(teamID: team, rest: rest)
        }
        if name.hasPrefix("group.") {
            name = String(name.dropFirst("group.".count))
        }

        return classify(name)
    }

    /// `.bundleID` for reverse-DNS names, otherwise `.name`. `nil` for names with no letters.
    public static func classify(_ name: String) -> OwnerKey? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if isReverseDNS(trimmed) { return .bundleID(trimmed) }
        let normalized = normalizeName(trimmed)
        // Too short or purely numeric names ("10237525771") identify nothing.
        guard normalized.count >= 3, !normalized.allSatisfy(\.isNumber) else { return nil }
        return .name(trimmed)
    }

    public static func isReverseDNS(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard !bytes.isEmpty else { return false }
        let first = bytes[0]
        guard (first >= 65 && first <= 90) || (first >= 97 && first <= 122) else { return false }

        var parts = 1
        var partLen = 0
        var firstDot = -1
        for i in 0..<bytes.count {
            let b = bytes[i]
            if b == 46 { // '.'
                guard partLen > 0 else { return false }
                if firstDot < 0 { firstDot = i }
                parts += 1
                partLen = 0
            } else if (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 95 {
                partLen += 1
            } else {
                return false
            }
        }
        guard partLen > 0, parts >= 2 else { return false }
        if parts == 2 {
            let tld = String(decoding: bytes[0..<firstDot], as: UTF8.self).lowercased()
            return tlds.contains(tld)
        }
        return true
    }

    /// Lowercased alphanumerics only: "Visual Studio Code" → "visualstudiocode".
    public static func normalizeName(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }

    /// "Google Chrome Helper-2024-05-01-101010.ips" → "Google Chrome Helper".
    static func crashReportAppName(_ fileName: String) -> String? {
        guard let match = fileName.firstMatch(of: #/^(.+?)[-_]\d{4}-\d{2}-\d{2}/#) else { return nil }
        let prefix = String(match.output.1)
        return prefix.isEmpty ? nil : prefix
    }

    /// Ten-character Apple team ID prefix (`UBF8T346G9.`), if present.
    static func teamPrefix(of name: String) -> String? {
        // "TEAMID.rest", or Adobe's glued "TEAMIDcom.vendor.rest".
        let bytes = Array(name.utf8)
        guard bytes.count >= 11 else { return nil }
        var hasDigit = false
        for i in 0..<10 {
            let b = bytes[i]
            if b >= 48 && b <= 57 {
                hasDigit = true
            } else if !(b >= 65 && b <= 90) {
                return nil
            }
        }
        guard hasDigit else { return nil }
        if bytes[10] != 46 { // '.'
            let rest = name.utf8.dropFirst(10)
            let matchesGlued = rest.starts(with: "com.".utf8) || rest.starts(with: "org.".utf8)
                || rest.starts(with: "net.".utf8) || rest.starts(with: "io.".utf8)
            guard matchesGlued else { return nil }
        }
        return String(decoding: bytes[0..<10], as: UTF8.self)
    }

    static func stripTrailingHostIdentifier(_ name: String) -> String {
        let parts = name.split(separator: ".")
        guard parts.count >= 3, let last = parts.last else { return name }
        let isHex = last.count == 12 && last.allSatisfy(\.isHexDigit)
        return (isUUID(String(last)) || isHex) ? parts.dropLast().joined(separator: ".") : name
    }

    static func isUUID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 36 else { return false }
        for i in 0..<36 {
            let b = bytes[i]
            if i == 8 || i == 13 || i == 18 || i == 23 {
                guard b == 45 else { return false } // '-'
            } else {
                let hex = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
                guard hex else { return false }
            }
        }
        return true
    }
}
