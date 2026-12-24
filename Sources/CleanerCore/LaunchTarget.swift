import Foundation

/// What a launchd job really depends on. `/bin/bash /Library/Foo/run.sh` is alive only while `run.sh` exists, although
/// `/bin/bash` always does.
public enum LaunchTarget {
    static let interpreters: Set<String> = ["sh", "bash", "zsh", "python", "python3", "perl", "ruby", "node", "osascript"]
    /// `open` flags that take no value, plus `-a`, whose value is the app itself.
    static let openFlags: Set<String> = ["-a", "-g", "-j", "-n", "-F", "-W"]

    /// The script or app an interpreter or `open` runs, else the program itself. Anything not plainly understood
    /// (inline code, unknown options, relative paths) falls back to the program, which keeps the job.
    public static func resolve(program: String?, arguments: [String]) -> String? {
        guard let executable = program ?? arguments.first else { return nil }
        let name = (executable as NSString).lastPathComponent
        var rest = arguments.dropFirst()
        if name == "open" {
            rest = rest.drop { openFlags.contains($0) }
        } else if !interpreters.contains(name) {
            return executable
        }
        guard let target = rest.first, target.hasPrefix("/") else { return executable }
        return target
    }
}
