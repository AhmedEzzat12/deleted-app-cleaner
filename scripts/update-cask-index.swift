#!/usr/bin/env swift
// Downloads Homebrew's cask data and writes Resources/cask-leftovers.json: for each cask, the leftover paths its
// `zap`/`uninstall` stanzas name, its bundle IDs (`uninstall quit`), app names and launchd labels.
// Usage: swift scripts/update-cask-index.swift
// Data: Homebrew/homebrew-cask, BSD-2-Clause (see Resources/THIRD_PARTY_NOTICES.md).

import Foundation

struct CaskEntry: Codable {
    var token: String
    var name: String
    var bundleIDs: [String]
    var apps: [String]
    var paths: [String]
    var labels: [String]
}

/// A stanza value may be a string, an array of strings, or (for `app`) dictionaries; keep the strings.
func strings(_ value: Any?) -> [String] {
    switch value {
    case let string as String: [string]
    case let array as [Any]: array.flatMap { strings($0) }
    default: []
    }
}

let source = URL(string: "https://formulae.brew.sh/api/cask.json")!
print("Downloading \(source)…")
let data = try Data(contentsOf: source)
guard let casks = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { fatalError("unexpected JSON") }

// Only paths inside the Library folders the app scans; everything else is irrelevant here.
let scannedRoots = ["~/Library/", "/Library/"]

var entries: [CaskEntry] = []
for cask in casks {
    guard let token = cask["token"] as? String else { continue }
    let name = (cask["name"] as? [String])?.first ?? token
    var bundleIDs: [String] = [], apps: [String] = [], paths: [String] = [], labels: [String] = []

    for artifact in cask["artifacts"] as? [[String: Any]] ?? [] {
        for (key, value) in artifact {
            switch key {
            case "app":
                apps += strings(value).filter { $0.hasSuffix(".app") }.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") }
            case "uninstall", "zap":
                for stanza in value as? [[String: Any]] ?? [] {
                    bundleIDs += strings(stanza["quit"])
                    labels += strings(stanza["launchctl"])
                    // `rmdir` only removes empty shared folders; `trash`/`delete` name the app's own leftovers.
                    let removed = strings(stanza["delete"]) + (key == "zap" ? strings(stanza["trash"]) : [])
                    paths += removed.filter { path in scannedRoots.contains { path.hasPrefix($0) } }
                    // Deleted app bundles identify the cask even though they're outside the scanned folders.
                    apps += removed.filter { $0.hasSuffix(".app") }.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                }
            default:
                break
            }
        }
    }

    // Many casks (e.g. pkg-based ones) name no app; recover their identity from what they remove.
    for path in paths {
        let file = (path as NSString).lastPathComponent
        if file.hasSuffix(".app") { apps.append((file as NSString).deletingPathExtension) }
        var id = file
        for suffix in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(suffix) { id = String(id.dropLast(suffix.count)) }
        let parts = id.split(separator: ".")
        if parts.count >= 3, !id.contains(where: { "*?[ ".contains($0) }), !id.lowercased().hasPrefix("com.apple."),
           parts.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }) {
            bundleIDs.append(id)
        }
    }

    func unique(_ list: [String]) -> [String] { var seen = Set<String>(); return list.filter { seen.insert($0).inserted } }
    let entry = CaskEntry(token: token, name: name, bundleIDs: unique(bundleIDs), apps: unique(apps), paths: unique(paths), labels: unique(labels))
    if !entry.paths.isEmpty || !entry.labels.isEmpty { entries.append(entry) }
}

entries.sort { $0.token < $1.token }
let output = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/cask-leftovers.json")
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
let json = try encoder.encode(entries)
try json.write(to: output)
print("\(casks.count) casks → \(entries.count) with leftover data, \(entries.reduce(0) { $0 + $1.paths.count }) paths, " +
      "\(json.count / 1024) KB → \(output.path)")
