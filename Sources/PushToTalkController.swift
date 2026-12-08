import Foundation
import os

/// Turns hotkey down/up events into exactly two tmux Spaces per long press:
/// one when the key has been held for `minHoldSeconds`, one on release.
///
/// Must be driven from the main thread. tmux commands run in order on a
/// private serial queue so the second Space can never overtake the first.
final class PushToTalkController {
    private enum Phase {
        /// Nothing held.
        case idle
        /// Hotkey held, waiting for the minimum hold time.
        case pending
        /// The start Space has been queued; release must send the stop Space.
        case active
        /// Hotkey held but disqualified (chord or other input); ignore until release.
        case suppressed
    }

    var tmux: TmuxClient
    var minHoldSeconds: Double
    /// Called on the main thread when recording starts (true) or ends (false).
    var onRecordingChange: ((Bool) -> Void)?
    /// Called on the main thread with a short user-facing problem description.
    var onProblem: ((String) -> Void)?

    private var phase: Phase = .idle
    private var pendingStart: DispatchWorkItem?

    private let queue = DispatchQueue(label: "local.ClaudeVoiceAnywhere.tmux")
    /// The client that received the start Space. Only touched on `queue`.
    private var startedClient: TmuxClient?

    private let log = Logger(subsystem: "local.ClaudeVoiceAnywhere", category: "ptt")

    init(tmux: TmuxClient, minHoldSeconds: Double) {
        self.tmux = tmux
        self.minHoldSeconds = minHoldSeconds
    }

    func handle(_ event: HotkeyEvent) {
        switch event {
        case .hotkeyDown(let alone):
            guard phase == .idle else { return }
            if alone {
                phase = .pending
                if minHoldSeconds <= 0 {
                    // No minimum hold: start right away. The release still
                    // always sends the stop Space.
                    holdThresholdReached()
                    return
                }
                let work = DispatchWorkItem { [weak self] in self?.holdThresholdReached() }
                pendingStart = work
                DispatchQueue.main.asyncAfter(deadline: .now() + minHoldSeconds, execute: work)
            } else {
                phase = .suppressed
            }

        case .otherInput:
            // Another key during the wait means this is a chord, not push-to-talk.
            // Once recording has started, other input is ignored.
            if phase == .pending {
                cancelPendingStart()
                phase = .suppressed
            }

        case .hotkeyUp:
            switch phase {
            case .pending:
                // Short tap: nothing was sent, so nothing to undo.
                cancelPendingStart()
                phase = .idle
            case .active:
                phase = .idle
                sendStopSpace()
            case .suppressed, .idle:
                phase = .idle
            }
        }
    }

    /// Releases an in-progress recording (sends the stop Space if the start
    /// Space went out) and waits until all queued tmux commands have finished.
    /// Used before quitting or reloading the config.
    func finishNow() {
        if phase == .pending { cancelPendingStart() }
        if phase == .active { sendStopSpace() }
        phase = .idle
        queue.sync {}
    }

    private func cancelPendingStart() {
        pendingStart?.cancel()
        pendingStart = nil
    }

    private func holdThresholdReached() {
        guard phase == .pending else { return }
        pendingStart = nil
        phase = .active
        let client = tmux
        queue.async { [weak self] in
            guard let self else { return }
            switch client.sessionStatus() {
            case .exists:
                let result = client.sendSpace()
                if result.succeeded {
                    self.startedClient = client
                    self.log.notice("Start Space sent to \(client.target, privacy: .public)")
                    DispatchQueue.main.async { self.onRecordingChange?(true) }
                } else {
                    self.log.error("Start Space failed: \(result.summary, privacy: .public)")
                    self.reportProblem("Could not send the start Space to \(client.target): \(result.summary)")
                }
            case .missing(let detail):
                self.log.notice("Session missing: \(detail, privacy: .public)")
                self.reportProblem("tmux session \"\(client.target)\" not found. Nothing was sent.")
            case .failed(let detail):
                self.log.error("has-session failed: \(detail, privacy: .public)")
                self.reportProblem("tmux check failed: \(detail). Nothing was sent.")
            }
        }
    }

    private func sendStopSpace() {
        queue.async { [weak self] in
            guard let self, let client = self.startedClient else { return }
            self.startedClient = nil
            let result = client.sendSpace()
            if result.succeeded {
                self.log.notice("Stop Space sent to \(client.target, privacy: .public)")
            } else {
                self.log.error("Stop Space failed: \(result.summary, privacy: .public)")
                self.reportProblem("Could not send the stop Space to \(client.target): \(result.summary)")
            }
            DispatchQueue.main.async { self.onRecordingChange?(false) }
        }
    }

    private func reportProblem(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onProblem?(message) }
    }
}
