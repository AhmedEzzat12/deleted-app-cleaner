import CleanerCore
import Foundation

struct DeletionOutcome: Sendable {
    struct Failure: Sendable, Identifiable {
        var path: String
        var message: String
        var id: String { path }
    }

    var removed: [String] = []
    var freedBytes: Int64 = 0
    var failures: [Failure] = []
    var permanent: Bool
}

/// Moves leftovers to the Trash or deletes them. System items go through one admin-authorized shell script.
struct DeletionService: Sendable {
    let home: String

    func delete(_ leftovers: [Leftover], permanent: Bool) -> DeletionOutcome {
        var outcome = DeletionOutcome(permanent: permanent)
        var adminItems: [Leftover] = []
        let fm = FileManager.default

        for leftover in leftovers {
            let path = leftover.item.path
            guard LeftoverLocations.isDeletable(path: path, home: home) else {
                outcome.failures.append(.init(path: path, message: "Refused: not inside a scanned location"))
                continue
            }
            // Re-check the disk: the scan may be minutes old.
            if leftover.item.kind != .packageReceipt {
                var info = stat()  // lstat: no extended-attribute reads, so no privacy prompt stalls the clean
                guard lstat(path, &info) == 0 else {
                    outcome.removed.append(path)  // already gone; nothing to do
                    continue
                }
                if info.st_mode & S_IFMT == S_IFLNK {
                    outcome.failures.append(.init(path: path, message: "Skipped: it became a symbolic link after the scan"))
                    continue
                }
            }
            let parent = (path as NSString).deletingLastPathComponent
            if leftover.item.kind == .packageReceipt || leftover.item.scope == .system || !fm.isWritableFile(atPath: parent) {
                adminItems.append(leftover)
                continue
            }
            do {
                if leftover.item.kind == .launchAgent {
                    _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", path], timeout: 10)
                }
                if permanent {
                    try fm.removeItem(atPath: path)
                } else {
                    try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                }
                outcome.removed.append(path)
                outcome.freedBytes += leftover.item.size ?? 0
            } catch {
                outcome.failures.append(.init(path: path, message: error.localizedDescription))
            }
        }

        if !adminItems.isEmpty {
            runAsAdmin(adminItems, permanent: permanent, outcome: &outcome)
        }
        return outcome
    }

    // MARK: - Admin batch

    private func runAsAdmin(_ leftovers: [Leftover], permanent: Bool, outcome: inout DeletionOutcome) {
        let trash = (home as NSString).appendingPathComponent(".Trash")
        let stamp = Int(Date().timeIntervalSince1970)
        var lines = ["export PATH=/usr/bin:/bin:/usr/sbin:/sbin"]

        for (index, leftover) in leftovers.enumerated() {
            let path = leftover.item.path
            let q = Shell.quote(path)
            var commands: [String] = []
            switch leftover.item.kind {
            case .launchDaemon:
                commands.append("launchctl bootout system \(q) >/dev/null 2>&1; true")
            case .launchAgent:
                commands.append("launchctl bootout gui/\(getuid()) \(q) >/dev/null 2>&1; true")
            default:
                break
            }
            if leftover.item.kind == .packageReceipt, let id = leftover.item.receipt?.packageID {
                if permanent {
                    commands.append("pkgutil --forget \(Shell.quote(id)) >/dev/null")
                } else {
                    // Trash mode must stay recoverable: move the receipt files instead of forgetting the package.
                    let receipts = LeftoverLocations.receiptsDirectory
                    let moves = ["plist", "bom"].map { ext -> String in
                        let source = Shell.quote((receipts as NSString).appendingPathComponent("\(id).\(ext)"))
                        let destination = Shell.quote((trash as NSString).appendingPathComponent("\(id) \(stamp)-\(index).\(ext)"))
                        return "{ [ ! -e \(source) ] || mv \(source) \(destination); }"
                    }
                    commands.append(moves.joined(separator: " && "))
                }
            } else if permanent {
                commands.append("rm -rf \(q)")
            } else {
                let name = (path as NSString).lastPathComponent
                let destination = (trash as NSString).appendingPathComponent("\(name) \(stamp)-\(index)")
                commands.append("mv \(q) \(Shell.quote(destination))")
            }
            let body = commands.joined(separator: " && ")
            lines.append("if { \(body); }; then echo \"OK:\(index)\"; else echo \"FAIL:\(index)\"; fi")
        }

        let script = lines.joined(separator: "\n")
        let appleScript = "do shell script \"\(Self.escapeForAppleScript(script))\" with administrator privileges"
        let result = Shell.run("/usr/bin/osascript", ["-e", appleScript], timeout: 600)

        // Parse per-item results even on failure: a timeout or crash can come after some items were removed.
        // `do shell script` returns output with \r line endings.
        let reported = Set(result.output.split(whereSeparator: \.isNewline).map(String.init))
        let failureMessage: String
        if result.status == 0 {
            failureMessage = "Could not remove (as administrator)"
        } else if result.error.contains("-128") {
            failureMessage = "Administrator authorization was cancelled"
        } else {
            let detail = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            failureMessage = "Admin script did not finish" + (detail.isEmpty ? " (timed out or was interrupted)" : ": \(detail)")
        }
        for (index, leftover) in leftovers.enumerated() {
            if reported.contains("OK:\(index)") {
                outcome.removed.append(leftover.item.path)
                outcome.freedBytes += leftover.item.size ?? 0
            } else {
                outcome.failures.append(.init(path: leftover.item.path, message: failureMessage))
            }
        }
    }

    static func escapeForAppleScript(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
