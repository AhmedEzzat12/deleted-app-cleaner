import CleanerCore
import Foundation

/// Persists what each clean moved, so it can be put back.
struct HistoryStore: Sendable {
    let home: String

    private var url: URL { AppStorage.directory(home: home, "Application Support").appendingPathComponent("clean-history.json") }

    func load() -> CleanHistory {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CleanHistory.self, from: $0) } ?? CleanHistory()
    }

    func save(_ history: CleanHistory) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(history).write(to: url, options: .atomic)
    }
}

struct RestoreOutcome: Sendable {
    var restored: Set<String> = []
    var failures: [DeletionOutcome.Failure] = []
}

/// Moves trashed items back to where they came from.
struct RestoreService: Sendable {
    let home: String

    func restore(_ items: [CleanedItem]) -> RestoreOutcome {
        var outcome = RestoreOutcome()
        var adminItems: [CleanedItem] = []
        for item in items {
            guard item.isRestorable(home: home), let trashPath = item.trashPath else {
                outcome.failures.append(.init(path: item.originalPath, message: "Can't be restored"))
                continue
            }
            var info = stat()
            if lstat(item.originalPath, &info) == 0 {
                outcome.failures.append(.init(path: item.originalPath, message: "Something is already there; it was left alone"))
            } else if lstat(trashPath, &info) != 0 {
                let denied = errno == EPERM || errno == EACCES
                outcome.failures.append(.init(path: item.originalPath, message: denied
                    ? "Reading the Trash needs Full Disk Access" : "No longer in the Trash"))
            } else if item.usedAdmin {
                adminItems.append(item)
            } else {
                do {
                    try FileManager.default.moveItem(atPath: trashPath, toPath: item.originalPath)
                    outcome.restored.insert(item.originalPath)
                } catch {
                    outcome.failures.append(.init(path: item.originalPath, message: error.localizedDescription))
                }
            }
        }
        guard !adminItems.isEmpty else { return outcome }

        let commands = adminItems.map { item -> String in
            let source = Shell.quote(item.trashPath!), destination = Shell.quote(item.originalPath)
            // launchd runs these as root. The history file and the Trash are writable by any process of this user, so
            // only something root already owned may become a background service again.
            let ownerCheck = item.kind.isBackgroundService ? "[ ! -L \(source) ] && [ \"$(stat -f %u \(source))\" = 0 ] && " : ""
            var command = "\(ownerCheck)[ ! -e \(destination) ] && mv \(source) \(destination)"
            if item.kind == .packageReceipt {
                // Receipts are a pair; the .bom sits next to the .plist under the same stamped name.
                let bom = Shell.quote((item.trashPath! as NSString).deletingPathExtension + ".bom")
                let bomDestination = Shell.quote((item.originalPath as NSString).deletingPathExtension + ".bom")
                command += " && { [ ! -e \(bom) ] || mv \(bom) \(bomDestination); }"
            }
            return command
        }
        let result = AdminScript.run(commands)
        for (index, item) in adminItems.enumerated() {
            if result.succeeded.contains(index) {
                outcome.restored.insert(item.originalPath)
            } else {
                outcome.failures.append(.init(path: item.originalPath, message: result.failureMessage))
            }
        }
        return outcome
    }
}

/// Runs shell commands behind one administrator prompt and reports which succeeded.
enum AdminScript {
    struct Result {
        var succeeded: Set<Int>
        var failureMessage: String
    }

    static func run(_ commands: [String]) -> Result {
        var lines = ["export PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        for (index, command) in commands.enumerated() {
            lines.append("if { \(command); }; then echo \"OK:\(index)\"; else echo \"FAIL:\(index)\"; fi")
        }
        let source = "do shell script \"\(escape(lines.joined(separator: "\n")))\" with administrator privileges"
        let result = Shell.run("/usr/bin/osascript", ["-e", source], timeout: 600)

        // Parse per-item results even on failure: a timeout or crash can come after some items were done.
        // `do shell script` returns output with \r line endings.
        let reported = Set(result.output.split(whereSeparator: \.isNewline).map(String.init))
        let message: String
        if result.status == 0 {
            message = "Could not be moved (as administrator)"
        } else if result.error.contains("-128") {
            message = "Administrator authorization was cancelled"
        } else {
            let detail = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            message = "Admin script did not finish" + (detail.isEmpty ? " (timed out or was interrupted)" : ": \(detail)")
        }
        return Result(succeeded: Set(commands.indices.filter { reported.contains("OK:\($0)") }), failureMessage: message)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
