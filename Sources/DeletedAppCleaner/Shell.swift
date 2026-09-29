import Foundation

enum Shell {
    struct Result: Sendable {
        var status: Int32
        var output: String
        var error: String
    }

    /// Runs an executable synchronously, killing it after `timeout`. Call off the main thread.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 60) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return Result(status: -1, output: "", error: error.localizedDescription)
        }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Drain stderr concurrently so a chatty tool can't fill the pipe and deadlock.
        let errorBox = ErrorBox()
        let errorReader = DispatchWorkItem { errorBox.data = stderr.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(execute: errorReader)

        let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errorReader.wait()
        killer.cancel()

        return Result(status: process.terminationStatus,
                      output: String(decoding: outputData, as: UTF8.self),
                      error: String(decoding: errorBox.data, as: UTF8.self))
    }

    /// POSIX single-quote escaping for use inside `sh` scripts.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private final class ErrorBox: @unchecked Sendable {
        var data = Data()
    }
}
