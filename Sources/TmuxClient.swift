import Foundation

/// Runs tmux via Foundation `Process` with an argument array (never a shell).
struct TmuxClient {
    let executablePath: String
    /// Optional `-L` socket name; empty means the default tmux server.
    let socketName: String
    /// Session name, or `session:window.pane`.
    let target: String
    var timeout: TimeInterval = 2.0

    enum SessionStatus {
        case exists
        case missing(String)
        case failed(String)
    }

    struct RunResult {
        var exitCode: Int32?
        var stdout: String = ""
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

    /// A target must be non-empty, must not look like an option, and must not
    /// contain control characters. An empty target would make tmux pick the
    /// most recent session, which could be the wrong one.
    static func isValidTarget(_ raw: String) -> Bool {
        let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !target.hasPrefix("-") else { return false }
        return !target.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private var trimmedTarget: String {
        target.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True for targets that are tmux IDs ($session, @window, %pane) or already exact.
    private var isLiteralTarget: Bool {
        guard let first = trimmedTarget.first else { return false }
        return "$@%=".contains(first)
    }

    /// Session part with "=" so tmux only accepts an exact name, never a
    /// prefix match against another session (e.g. "mykanban-s" vs "mykanban-secretary").
    var exactSessionTarget: String {
        let session = trimmedTarget.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? trimmedTarget
        return isLiteralTarget ? session : "=" + session
    }

    /// Pane target for send-keys. A bare "=name" is rejected by send-keys, so a
    /// session-only target becomes "=name:" (the session's current window).
    var exactPaneTarget: String {
        if isLiteralTarget { return trimmedTarget }
        return trimmedTarget.contains(":") ? "=" + trimmedTarget : "=" + trimmedTarget + ":"
    }

    /// `tmux has-session -t =<session>`
    func sessionStatus() -> SessionStatus {
        guard Self.isValidTarget(target) else { return .failed("No tmux target is set") }
        let result = run(["has-session", "-t", exactSessionTarget])
        if result.succeeded { return .exists }
        if result.error == nil, result.exitCode == 1 { return .missing(result.summary) }
        return .failed(result.summary)
    }

    /// `tmux send-keys -t =<target> Space`
    func sendSpace() -> RunResult {
        sendKey("Space")
    }

    /// `tmux send-keys -t =<target> Enter`
    func sendEnter() -> RunResult {
        sendKey("Enter")
    }

    private func sendKey(_ key: String) -> RunResult {
        guard Self.isValidTarget(target) else {
            return RunResult(exitCode: nil, stderr: "", error: "No tmux target is set")
        }
        return run(["send-keys", "-t", exactPaneTarget, key])
    }

    /// `tmux capture-pane -p -t =<target>` (read-only), parsed for Claude
    /// Code's voice indicator and prompt text.
    func paneSnapshot() -> PaneSnapshot {
        guard Self.isValidTarget(target) else {
            return PaneSnapshot(state: .unavailable("No tmux target is set"), prompt: nil)
        }
        let result = run(["capture-pane", "-p", "-t", exactPaneTarget])
        guard result.succeeded else { return PaneSnapshot(state: .unavailable(result.summary), prompt: nil) }
        return ClaudeFooter.snapshot(fromPane: result.stdout)
    }

    func paneVoiceState() -> PaneVoiceState {
        paneSnapshot().state
    }

    /// `tmux list-sessions -F #{session_name}`. No running server counts as
    /// an empty list rather than an error.
    func listSessions() -> Result<[String], TmuxError> {
        let result = run(["list-sessions", "-F", "#{session_name}"])
        if result.succeeded {
            let names = result.stdout.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
            return .success(names)
        }
        if result.error == nil, result.stderr.contains("no server running") || result.stderr.contains("error connecting") {
            return .success([])
        }
        return .failure(TmuxError(message: result.summary))
    }

    struct TmuxError: Error {
        let message: String
    }

    private var baseArguments: [String] {
        let socket = socketName.trimmingCharacters(in: .whitespacesAndNewlines)
        return socket.isEmpty ? [] : ["-L", socket]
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
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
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

        // Drain stdout while tmux runs so a long listing cannot fill the pipe.
        var stdoutData = Data()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 1.0)
            return RunResult(exitCode: nil, stderr: "", error: "tmux did not respond within \(timeout) s")
        }
        _ = drained.wait(timeout: .now() + 1.0)

        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return RunResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            error: nil)
    }
}
