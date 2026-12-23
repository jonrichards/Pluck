import Foundation

/// Reopens an app once a process has exited, through a helper shell that outlives that process.
/// The helper only ever waits: it gives up after `timeout` without opening anything, and never signals the process.
final class AppRelauncher {
    /// How a finished helper ended.
    enum Outcome: Equatable {
        case reopened
        case openFailed
        case timedOut
        case cancelled
    }

    /// How long a relaunch waits for Pluck to exit before giving up.
    static let defaultTimeout: TimeInterval = 15

    let timeout: TimeInterval

    private let process = Process()
    private let standardError: Pipe?

    private static let script = """
        pid=$0; polls=$1; interval=$2; diagnose=$3; shift 3
        note() { echo "$1" >&2; "$diagnose" "$1" 2>/dev/null; }
        while /bin/kill -0 "$pid" 2>/dev/null; do
            if [ "$polls" -le 0 ]; then
                note "Pluck relaunch: process $pid is still running, giving up without reopening"
                exit 2
            fi
            polls=$((polls - 1))
            /bin/sleep "$interval"
        done
        "$@" && exit 0
        note "Pluck relaunch: could not reopen the app ($*)"
        exit 1
        """

    /// - Parameters:
    ///   - openCommand: Executable path and arguments run once `processIdentifier` has exited.
    ///   - diagnosticCommand: Executable that receives a failure message as its only argument.
    ///   - capturesStandardError: Collects the helper's failure messages for `standardErrorOutput()`.
    init(
        processIdentifier: pid_t,
        openCommand: [String],
        timeout: TimeInterval = AppRelauncher.defaultTimeout,
        pollInterval: TimeInterval = 0.05,
        diagnosticCommand: String = "/usr/bin/logger",
        shellURL: URL = URL(fileURLWithPath: "/bin/sh"),
        capturesStandardError: Bool = false
    ) {
        self.timeout = timeout
        let polls = Int((timeout / pollInterval).rounded(.up))
        process.executableURL = shellURL
        process.arguments = ["-c", Self.script, String(processIdentifier), String(polls), String(pollInterval), diagnosticCommand] + openCommand
        standardError = capturesStandardError ? Pipe() : nil
        if let standardError {
            process.standardError = standardError
        }
    }

    /// Starts the helper, throwing when it cannot be launched.
    func start() throws {
        try process.run()
    }

    /// Stops a waiting helper so that it never opens the app.
    func cancel() {
        if process.isRunning {
            process.terminate()
        }
    }

    /// Blocks until the helper has finished and reports how it ended.
    func waitForOutcome() -> Outcome {
        process.waitUntilExit()
        guard process.terminationReason == .exit else { return .cancelled }
        switch process.terminationStatus {
        case 0:
            return .reopened
        case 2:
            return .timedOut
        default:
            return .openFailed
        }
    }

    /// The failure messages the helper wrote, when created with `capturesStandardError`.
    func standardErrorOutput() -> String {
        guard let standardError else { return "" }
        return String(data: standardError.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
