import Foundation

/// Runs tmux via Foundation `Process` with an argument array (never a shell).
struct TmuxClient {
    let executablePath: String
    /// Optional `-L` socket name; empty means the default tmux server.
    let socketName: String
    let target: String
    var timeout: TimeInterval = 2.0

    enum SessionStatus {
        case exists
        case missing(String)
        case failed(String)
    }

    struct RunResult {
        var exitCode: Int32?
        var stderr: String
        var error: String?

        var succeeded: Bool { error == nil && exitCode == 0 }

        /// A short description suitable for a notification or the menu.
        var summary: String {
            if let error { return error }
            let firstLine = stderr.split(separator: "\n").first.map(String.init) ?? ""
            if !firstLine.isEmpty { return firstLine }
            return "tmux exited with status \(exitCode ?? -1)"
        }
    }

    /// `tmux has-session -t <target>`
    func sessionStatus() -> SessionStatus {
        let result = run(["has-session", "-t", target])
        if result.succeeded { return .exists }
        if result.error == nil, result.exitCode == 1 { return .missing(result.summary) }
        return .failed(result.summary)
    }

    /// `tmux send-keys -t <target> Space`
    func sendSpace() -> RunResult {
        run(["send-keys", "-t", target, "Space"])
    }

    private var baseArguments: [String] {
        socketName.isEmpty ? [] : ["-L", socketName]
    }

    private func run(_ arguments: [String]) -> RunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = baseArguments + arguments

        // Drop TMUX/TMUX_PANE so the client always talks to the default server
        // (or the configured -L socket), never to whatever server an inherited
        // environment happens to point at.
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        process.environment = environment

        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            return RunResult(
                exitCode: nil, stderr: "",
                error: "Could not run \(executablePath): \(error.localizedDescription)")
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 1.0)
            return RunResult(
                exitCode: nil, stderr: "",
                error: "tmux did not respond within \(timeout) s")
        }

        let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return RunResult(exitCode: process.terminationStatus, stderr: stderr, error: nil)
    }
}
