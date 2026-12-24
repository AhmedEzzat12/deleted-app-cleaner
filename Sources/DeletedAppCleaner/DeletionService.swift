import AppKit
import CleanerCore
import Foundation

struct DeletionOutcome: Sendable {
    struct Failure: Sendable, Identifiable {
        var path: String
        var message: String
        var id: String { path }
    }

    var removed: [String] = []
    /// What was moved and where to, for the history.
    var items: [CleanedItem] = []
    var freedBytes: Int64 = 0
    var failures: [Failure] = []
    var permanent: Bool
}

/// Asks LaunchServices directly whether an app exists, independent of the Spotlight-based scan.
enum LiveApps {
    /// The app owning `owner`, if it is on disk now and not in the Trash or a local build folder.
    /// - Parameter ignoring: folder prefix whose copies don't count, such as an updater's staging area.
    static func installedApp(for owner: OwnerKey, home: String = NSHomeDirectory(), ignoring: String? = nil) -> URL? {
        let id: String
        switch owner {
        case .bundleID(let bundleID): id = bundleID
        case .teamGroup(_, let rest) where CandidateExtractor.isReverseDNS(rest):
            id = rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest
        default: return nil
        }
        // com.foo.App.helper belongs to com.foo.App; stop before the bare vendor.
        var parts = id.split(separator: ".")
        repeat {
            let urls = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: parts.joined(separator: "."))
            if let url = urls.first(where: {
                !$0.path.contains("/.Trash/")
                    && !(ignoring.map($0.path.hasPrefix) ?? false)
                    && LocalBuild.classify(path: $0.path, home: home) == nil
                    && FileManager.default.fileExists(atPath: $0.path)
            }) {
                return url
            }
            parts.removeLast()
        } while parts.count >= 3
        return nil
    }
}

/// Moves leftovers to the Trash or deletes them. System items go through one admin-authorized shell script.
struct DeletionService: Sendable {
    let home: String

    /// Removes an installed app, then what it leaves behind. If the app can't be removed, its data isn't touched.
    func uninstall(_ plan: [Leftover], name: String, permanent: Bool) -> DeletionOutcome {
        let names = Dictionary(plan.map { ($0.id, name) }, uniquingKeysWith: { first, _ in first })
        var outcome = delete(plan.filter { $0.item.kind == .application }, appNames: names, permanent: permanent, uninstalling: true)
        guard !outcome.removed.isEmpty, outcome.failures.isEmpty else { return outcome }
        let rest = delete(plan.filter { $0.item.kind != .application }, appNames: names, permanent: permanent, uninstalling: true)
        outcome.removed += rest.removed
        outcome.items += rest.items
        outcome.freedBytes += rest.freedBytes
        outcome.failures += rest.failures
        return outcome
    }

    /// - Parameters:
    ///   - appNames: display name per leftover path, for the history.
    ///   - uninstalling: the app was in use until a moment ago, so items changing since the scan is expected.
    func delete(_ leftovers: [Leftover], appNames: [String: String], permanent: Bool, uninstalling: Bool = false) -> DeletionOutcome {
        var outcome = DeletionOutcome(permanent: permanent)
        var adminItems: [Leftover] = []
        let fm = FileManager.default

        func finish(_ leftover: Leftover, trashPath: String?, usedAdmin: Bool) {
            let path = leftover.item.path
            outcome.removed.append(path)
            outcome.freedBytes += leftover.item.size ?? 0
            outcome.items.append(CleanedItem(originalPath: path, trashPath: trashPath, size: leftover.item.size ?? 0,
                                             appName: appNames[path] ?? leftover.owner.displayString,
                                             kind: leftover.item.kind, usedAdmin: usedAdmin))
        }

        for leftover in leftovers {
            let path = leftover.item.path
            if let reason = refusal(for: leftover, uninstalling: uninstalling) {
                outcome.failures.append(.init(path: path, message: reason))
                continue
            }
            var info = stat()
            guard lstat(path, &info) == 0 else {
                outcome.removed.append(path)  // already gone; nothing to do
                continue
            }
            let parent = (path as NSString).deletingLastPathComponent
            if leftover.item.kind == .packageReceipt || leftover.item.scope == .system || !fm.isWritableFile(atPath: parent)
                || leftover.item.kind == .application && info.st_uid != getuid() {
                adminItems.append(leftover)
                continue
            }
            do {
                if leftover.item.kind == .launchAgent {
                    _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", path], timeout: 10)
                }
                if permanent {
                    try fm.removeItem(atPath: path)
                    finish(leftover, trashPath: nil, usedAdmin: false)
                } else {
                    var trashed: NSURL?
                    try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trashed)
                    finish(leftover, trashPath: trashed?.path, usedAdmin: false)
                }
            } catch {
                outcome.failures.append(.init(path: path, message: error.localizedDescription))
            }
        }

        guard !adminItems.isEmpty else { return outcome }
        let stamp = Int(Date().timeIntervalSince1970)
        let trashPaths = adminItems.enumerated().map { trashPath(for: $1, stamp: stamp, index: $0) }
        let result = AdminScript.run(zip(adminItems, trashPaths).map { command(for: $0, trashPath: $1, permanent: permanent) })
        for (index, leftover) in adminItems.enumerated() {
            if result.succeeded.contains(index) {
                finish(leftover, trashPath: permanent ? nil : trashPaths[index], usedAdmin: true)
            } else {
                outcome.failures.append(.init(path: leftover.item.path, message: result.failureMessage))
            }
        }
        return outcome
    }

    /// Last look before touching anything: the scan may be minutes old. Returns why the item must stay.
    private func refusal(for leftover: Leftover, uninstalling: Bool) -> String? {
        let item = leftover.item
        if item.kind == .application {
            guard case .bundleID(let id) = leftover.owner, UninstallPlanner.isUninstallable(path: item.path, bundleID: id, home: home),
                  InstalledAppCollector.readBundle(at: item.path, teamID: nil)?.bundleID == id else { return "Refused: not an app that can be uninstalled" }
            return nil
        }
        if item.kind == .localBuild || item.kind == .xcodeArchive {
            guard LocalBuild.isDeletable(path: item.path, kind: item.kind, home: home) else {
                return "Refused: not a recognized local build"
            }
            let current = Bundle.main.bundlePath
            if item.path == current || current.hasPrefix(item.path + "/") {
                return "Kept: this is the currently running copy of Deleted App Cleaner"
            }
            var info = stat()
            if lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return "Kept: it is a symbolic link" }
            let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }
            if running.contains(where: { $0 == item.path || $0.hasPrefix(item.path + "/") }) {
                return "Kept: a build inside this folder is currently running"
            }
            return nil
        }
        guard LeftoverLocations.isDeletable(path: item.path, home: home) else { return "Refused: not inside a scanned location" }
        let library = (home as NSString).appendingPathComponent("Library") + "/"
        if let app = LiveApps.installedApp(for: leftover.owner, home: home, ignoring: uninstalling ? library : nil) {
            return "Kept: \(app.deletingPathExtension().lastPathComponent) is installed"
        }
        // Rewritten or replaced since the scan means something is using it. (lstat only: no privacy prompts.)
        if !uninstalling, let scanned = item.identity, let current = FileIdentity(path: item.path), current != scanned {
            return "Kept: it changed after the scan, so something may be using it"
        }
        var info = stat()
        if lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return "Kept: it is a symbolic link" }
        return nil
    }

    // MARK: - Admin batch

    private func trashPath(for leftover: Leftover, stamp: Int, index: Int) -> String {
        let trash = (home as NSString).appendingPathComponent(".Trash")
        let name = (leftover.item.path as NSString).lastPathComponent
        // Receipts keep their extension last, so the .plist and .bom stay recognizable as a pair.
        let stamped = leftover.item.kind == .packageReceipt
            ? "\((name as NSString).deletingPathExtension) \(stamp)-\(index).plist" : "\(name) \(stamp)-\(index)"
        return (trash as NSString).appendingPathComponent(stamped)
    }

    private func command(for leftover: Leftover, trashPath: String, permanent: Bool) -> String {
        let path = leftover.item.path
        let source = Shell.quote(path)
        var commands: [String] = []
        switch leftover.item.kind {
        case .launchDaemon:
            commands.append("launchctl bootout system \(source) >/dev/null 2>&1; true")
        case .launchAgent:
            commands.append("launchctl bootout gui/\(getuid()) \(source) >/dev/null 2>&1; true")
        default:
            break
        }
        if leftover.item.kind == .packageReceipt, let id = leftover.item.receipt?.packageID {
            if permanent {
                commands.append("pkgutil --forget \(Shell.quote(id)) >/dev/null")
            } else {
                // Trash mode must stay recoverable: move the receipt files instead of forgetting the package.
                let bom = Shell.quote((path as NSString).deletingPathExtension + ".bom")
                let trashedBom = Shell.quote((trashPath as NSString).deletingPathExtension + ".bom")
                commands.append("mv \(source) \(Shell.quote(trashPath)) && { [ ! -e \(bom) ] || mv \(bom) \(trashedBom); }")
            }
        } else if permanent {
            commands.append("rm -rf \(source)")
        } else {
            commands.append("mv \(source) \(Shell.quote(trashPath))")
        }
        return commands.joined(separator: " && ")
    }
}
