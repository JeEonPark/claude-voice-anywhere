import Foundation
import os

/// Turns hotkey down/up events into Claude Code dictation. The behaviour
/// follows Claude Code's own voice mode (`voice.mode` in its settings, read
/// fresh at every press):
///
/// Tap mode (`/voice tap`): one Space starts recording, a second Space stops
/// and transcribes. Claude Code 2.1.333 has timing rules that make blind
/// Spaces unreliable:
///   - a Space within 120 ms of the previous one counts as key repeat, not as
///     a toggle (so a quick stop was ignored and recording kept going);
///   - a start Space within 700 ms of the previous Space is ignored;
///   - while transcribing ("Transcribing…") Space does not toggle.
/// So the controller keeps a cooldown before a start, a minimum gap before a
/// stop, and (when `checkPaneState` is on) reads the target pane read-only to
/// see whether Claude Code is recording, transcribing or idle. It never sends
/// a stop when Claude Code already stopped, and sends at most one extra Space
/// if REC is still showing after the stop.
///
/// Hold mode (`/voice hold`): Claude Code detects a held Space from key
/// auto-repeat (5 Spaces in a row start recording; recording ends 200 ms
/// after the last Space). The controller sends Space at a repeat-like
/// interval while the hotkey is held, stops on release, then watches the pane
/// until the transcript is in the prompt and presses Enter once.
///
/// Must be driven from the main thread. tmux commands run in order on a
/// private serial queue.
final class PushToTalkController {
    private enum Phase {
        /// Nothing held.
        case idle
        /// Hotkey held, waiting for the minimum hold time.
        case pending
        /// The start has been queued; release must queue the stop.
        case active
        /// Hotkey held but disqualified (chord or other input); ignore until release.
        case suppressed
    }

    /// One press of the hotkey, shared between the main thread (release) and
    /// the tmux queue.
    private final class Press {
        let generation: Int
        private let lock = NSLock()
        private var released = false

        init(generation: Int) {
            self.generation = generation
        }

        var isReleased: Bool {
            lock.lock()
            defer { lock.unlock() }
            return released
        }

        func markReleased() {
            lock.lock()
            released = true
            lock.unlock()
        }

        // Only touched on the tmux queue.
        /// Tap mode: set while Claude Code is (believed to be) recording.
        var client: TmuxClient?
        var startSentAt: Date?
        /// Tap mode: Claude Code showed REC (or Transcribing) after our start.
        var confirmed = false
        /// Tap mode: the pane showed Claude Code's prompt box before the start.
        var looksLikeClaude = false
        /// Tap mode: the footer changed after the start Space, even if no known
        /// indicator appeared (e.g. its text changed in a newer Claude Code).
        var footerChanged = false
    }

    /// Values captured on the main thread for one press.
    private struct Options {
        let client: TmuxClient
        let checkPane: Bool
        let minGap: TimeInterval
        let holdInterval: TimeInterval
    }

    var tmux: TmuxClient {
        didSet {
            if oldValue.target != tmux.target || oldValue.socketName != tmux.socketName {
                queue.async { self.footerSeen = false }
            }
        }
    }
    var minHoldSeconds: Double
    /// Tap mode: minimum time between the start and the stop Space.
    var minStartStopGap: TimeInterval = 0.5
    /// Read Claude Code's pane to stay in sync with its dictation state.
    var checkPaneState = true
    /// Hold mode: time between repeated Spaces while the hotkey is held.
    var holdRepeatInterval: TimeInterval = 0.04
    /// Where Claude Code's voice mode comes from (read on the tmux queue).
    var voiceConfigProvider: () -> ClaudeVoiceConfig = { ClaudeVoiceSettings.read() }

    // Timing details; tests shorten some of them.
    /// Claude Code ignores a tap-mode start within 700 ms of the previous Space.
    var tapStartCooldown: TimeInterval = 0.8
    var startConfirmTimeout: TimeInterval = 0.6
    var stopConfirmTimeout: TimeInterval = 1.0
    var processingWaitTimeout: TimeInterval = 4.0
    var pollInterval: TimeInterval = 0.05
    /// Claude Code needs 5 Spaces in a row before hold-mode recording starts;
    /// fewer would leave stray spaces in the prompt.
    var holdActivationSpaces = 6
    var maxHoldDuration: TimeInterval = 600
    var enterTimeout: TimeInterval = 10

    /// Called on the main thread when recording starts (true) or ends (false).
    var onRecordingChange: ((Bool) -> Void)?
    /// Called on the main thread with a short user-facing problem description.
    var onProblem: ((String) -> Void)?

    private var phase: Phase = .idle
    private var pendingStart: DispatchWorkItem?
    private var currentPress: Press?

    private let queue = DispatchQueue(label: "local.ClaudeVoiceAnywhere.tmux")
    /// True once Claude Code's voice indicator has been seen for the current
    /// target, i.e. the footer can be trusted. Only touched on `queue`.
    private var footerSeen = false
    /// When the app last sent a Space. Only touched on `queue`.
    private var lastSpaceAt: Date?

    /// Increases with every press; lets a pending hold-mode Enter give way to
    /// a new press. Read from the queue, written on main.
    private let generationLock = NSLock()
    private var generationValue = 0
    private var currentGeneration: Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generationValue
    }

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
                    // No minimum hold: start right away.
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
                release()
            case .suppressed, .idle:
                phase = .idle
            }
        }
    }

    /// Releases an in-progress press (stops a recording that was started) and
    /// waits until all queued tmux commands have finished. Used before
    /// quitting or changing the hotkey.
    func finishNow() {
        if phase == .pending { cancelPendingStart() }
        if phase == .active { release() }
        phase = .idle
        bumpGeneration()  // let a pending hold-mode Enter wait give up
        queue.sync {}
    }

    private func cancelPendingStart() {
        pendingStart?.cancel()
        pendingStart = nil
    }

    @discardableResult
    private func bumpGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        generationValue += 1
        return generationValue
    }

    private func currentOptions() -> Options {
        Options(
            client: tmux, checkPane: checkPaneState, minGap: max(0.2, minStartStopGap),
            holdInterval: min(max(holdRepeatInterval, 0.01), 0.15))
    }

    private func holdThresholdReached() {
        guard phase == .pending else { return }
        pendingStart = nil
        phase = .active
        let press = Press(generation: bumpGeneration())
        currentPress = press
        let options = currentOptions()
        queue.async { [weak self] in self?.runPress(press, options) }
    }

    private func release() {
        guard let press = currentPress else { return }
        currentPress = nil
        press.markReleased()
        let options = currentOptions()
        queue.async { [weak self] in self?.runTapStop(press, options) }
    }

    // MARK: - tmux queue

    private func runPress(_ press: Press, _ options: Options) {
        let client = options.client
        let voice = voiceConfigProvider()
        guard voice.mode.isUsable else {
            log.notice("Voice mode is not usable; nothing sent")
            reportProblem("Voice mode is off in Claude Code. Type /voice tap or /voice hold there. Nothing was sent.")
            return
        }

        switch client.sessionStatus() {
        case .exists:
            break
        case .missing(let detail):
            log.notice("Session missing: \(detail, privacy: .public)")
            reportProblem("tmux session \"\(client.target)\" not found. Nothing was sent.")
            return
        case .failed(let detail):
            log.error("has-session failed: \(detail, privacy: .public)")
            reportProblem("tmux check failed: \(detail). Nothing was sent.")
            return
        }

        if voice.mode == .hold {
            runHold(press, options, autoSubmit: voice.autoSubmit)
        } else {
            runTapStart(press, options)
        }
    }

    /// Waits while Claude Code is transcribing. Returns the latest snapshot,
    /// or nil if the press was released or the wait timed out.
    private func waitWhileProcessing(_ press: Press, _ client: TmuxClient) -> PaneSnapshot? {
        var snapshot = client.paneSnapshot()
        guard snapshot.state == .processing else { return snapshot }
        footerSeen = true
        log.notice("Claude Code is still transcribing; waiting")
        let deadline = Date().addingTimeInterval(processingWaitTimeout)
        while snapshot.state == .processing {
            if press.isReleased {
                log.notice("Released while Claude Code was still transcribing; nothing sent")
                return nil
            }
            if Date() >= deadline {
                reportProblem("Claude Code is still transcribing the previous recording. Nothing was sent.")
                return nil
            }
            Thread.sleep(forTimeInterval: pollInterval)
            snapshot = client.paneSnapshot()
        }
        return snapshot
    }

    // MARK: Tap mode

    private func runTapStart(_ press: Press, _ options: Options) {
        let client = options.client

        var footerBefore = ""
        if options.checkPane {
            guard let snapshot = waitWhileProcessing(press, client) else { return }
            if snapshot.state == .recording {
                // Already recording (e.g. started by hand): adopt it, and let
                // the release stop it.
                footerSeen = true
                press.client = client
                press.confirmed = true
                log.notice("Claude Code is already recording; start Space not needed")
                notifyRecording(true)
                return
            }
            var logged = ""
            logSnapshot(snapshot, context: "Tap start", last: &logged)
            footerBefore = snapshot.footer
            press.looksLikeClaude = snapshot.prompt != nil
        }

        // Claude Code ignores a start Space that comes too soon after the
        // previous Space; wait out the cooldown (unless the key is released).
        if let last = lastSpaceAt {
            while Date().timeIntervalSince(last) < tapStartCooldown {
                if press.isReleased {
                    log.notice("Released during the start cooldown; nothing sent")
                    return
                }
                Thread.sleep(forTimeInterval: pollInterval)
            }
        }

        let result = client.sendSpace()
        guard result.succeeded else {
            log.error("Start Space failed: \(result.summary, privacy: .public)")
            reportProblem("Could not send the start Space to \(client.target): \(result.summary)")
            return
        }
        lastSpaceAt = Date()
        press.client = client
        press.startSentAt = lastSpaceAt
        log.notice("Start Space sent to \(client.target, privacy: .public)")
        notifyRecording(true)

        guard options.checkPane else { return }
        let deadline = Date().addingTimeInterval(startConfirmTimeout)
        while true {
            let snapshot = client.paneSnapshot()
            if snapshot.state == .recording || snapshot.state == .processing {
                press.confirmed = true
                footerSeen = true
                return
            }
            if snapshot.footer != footerBefore { press.footerChanged = true }
            if Date() >= deadline { break }
            Thread.sleep(forTimeInterval: pollInterval)
        }
        if footerSeen || (press.looksLikeClaude && !press.footerChanged) {
            log.notice("Start Space had no visible effect")
            reportProblem("Claude Code did not start recording. Is its prompt empty? Press again in a moment.")
        } else {
            log.notice("Start not confirmed on screen (indicator not recognised)")
        }
    }

    private func runTapStop(_ press: Press, _ options: Options) {
        guard let client = press.client else { return }  // nothing was started (or hold mode)
        press.client = nil
        defer { notifyRecording(false) }

        // A Space within 120 ms of the previous one counts as key repeat, so
        // keep a gap after the start before stopping.
        if let sentAt = press.startSentAt {
            let remaining = options.minGap - Date().timeIntervalSince(sentAt)
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }

        var state = PaneVoiceState.unavailable("not checked")
        if options.checkPane {
            let snapshot = client.paneSnapshot()
            var logged = ""
            logSnapshot(snapshot, context: "Tap stop", last: &logged)
            state = snapshot.state
            switch state {
            case .processing:
                footerSeen = true
                log.notice("Claude Code is already transcribing; stop Space not needed")
                return
            case .idle where press.confirmed || footerSeen:
                log.notice("Claude Code is not recording; stop Space not needed")
                return
            case .idle where press.looksLikeClaude && !press.footerChanged:
                // Claude Code's prompt box is there and nothing changed after
                // the start Space: it did not start, so do not "stop" it
                // (that Space would start a recording).
                log.notice("Start had no visible effect; stop Space not needed")
                return
            case .recording, .warmingUp:
                footerSeen = true
            case .idle, .unavailable:
                // The indicator cannot be read (not a Claude Code prompt, or
                // an unknown indicator appeared): stop blindly, so a recording
                // is never left running.
                break
            }
        }

        let result = client.sendSpace()
        guard result.succeeded else {
            log.error("Stop Space failed: \(result.summary, privacy: .public)")
            reportProblem("Could not send the stop Space to \(client.target): \(result.summary)")
            return
        }
        lastSpaceAt = Date()
        log.notice("Stop Space sent to \(client.target, privacy: .public)")

        guard options.checkPane, state == .recording else { return }
        if waitForState(client, timeout: stopConfirmTimeout, { $0 != .recording }) { return }

        // Still recording: the stop Space was lost. Send exactly one more.
        log.notice("Still recording after the stop Space; sending one more Space")
        let retry = client.sendSpace()
        lastSpaceAt = Date()
        guard retry.succeeded else {
            reportProblem("Could not send the stop Space to \(client.target): \(retry.summary)")
            return
        }
        if !waitForState(client, timeout: stopConfirmTimeout, { $0 != .recording }) {
            reportProblem("Claude Code still shows REC in \(client.target) after two stop Spaces. Please check it.")
        }
    }

    // MARK: Hold mode

    private func runHold(_ press: Press, _ options: Options, autoSubmit: Bool) {
        let client = options.client

        var promptBefore = ""
        if options.checkPane {
            guard let snapshot = waitWhileProcessing(press, client) else { return }
            promptBefore = snapshot.prompt ?? ""
            var logged = ""
            logSnapshot(snapshot, context: "Hold start", last: &logged)
        }

        // Send Space like key auto-repeat until the hotkey is released.
        let started = Date()
        var sent = 0
        var releaseNoted = false
        while true {
            let sendStarted = Date()
            let result = client.sendSpace()
            guard result.succeeded else {
                reportProblem("Could not send Space to \(client.target): \(result.summary)")
                break
            }
            sent += 1
            lastSpaceAt = Date()
            if sent == 1 {
                log.notice("Hold: first Space sent to \(client.target, privacy: .public)")
                notifyRecording(true)
            }
            if press.isReleased {
                if !releaseNoted {
                    releaseNoted = true
                    notifyRecording(false)
                }
                // Finish the activation burst even on a quick release, so the
                // first Spaces never stay behind as stray spaces in the prompt.
                if sent >= holdActivationSpaces { break }
            }
            if Date().timeIntervalSince(started) > maxHoldDuration {
                log.notice("Hold: maximum duration reached")
                break
            }
            let elapsed = Date().timeIntervalSince(sendStarted)
            Thread.sleep(forTimeInterval: max(0.005, options.holdInterval - elapsed))
        }
        if sent > 0 && !releaseNoted { notifyRecording(false) }
        log.notice("Hold: stopped after \(sent) Spaces")
        guard sent > 0 else { return }

        if autoSubmit {
            log.notice("Hold: Claude Code auto-submits; not pressing Enter")
            return
        }
        guard options.checkPane else {
            log.notice("Hold: screen check is off; not pressing Enter")
            return
        }
        pressEnterWhenTranscribed(client, promptBefore: promptBefore, generation: press.generation)
    }

    /// Watches the pane until dictation has finished and new text is in the
    /// prompt, then sends one Enter. The text must differ from what was in
    /// the prompt before the press and must have stopped changing for a
    /// moment, and Claude Code must not show recording or processing. Never
    /// sends Enter for an empty or unchanged prompt; gives up after
    /// `enterTimeout` (transcription can take a few seconds).
    private func pressEnterWhenTranscribed(_ client: TmuxClient, promptBefore: String, generation: Int) {
        let deadline = Date().addingTimeInterval(enterTimeout)
        var sawActivity = false
        var idleSince: Date?
        var lastPrompt: String?
        var promptStableSince = Date()
        var lastLogged = ""
        while Date() < deadline {
            if currentGeneration != generation {
                log.notice("Hold: a new press started; not pressing Enter for the previous one")
                return
            }
            let snapshot = client.paneSnapshot()
            let now = Date()
            logSnapshot(snapshot, context: "Hold watch", last: &lastLogged)
            if snapshot.prompt != lastPrompt {
                lastPrompt = snapshot.prompt
                promptStableSince = now
            }
            switch snapshot.state {
            case .warmingUp, .recording, .processing:
                sawActivity = true
                idleSince = nil
            case .idle:
                if idleSince == nil { idleSince = now }
                let idleFor = now.timeIntervalSince(idleSince ?? now)
                if let prompt = snapshot.prompt, !prompt.isEmpty, prompt != promptBefore,
                    now.timeIntervalSince(promptStableSince) >= 0.5
                {
                    let result = client.sendEnter()
                    if result.succeeded {
                        log.notice("Hold: transcript is in the prompt; Enter sent")
                    } else {
                        reportProblem("Could not send Enter to \(client.target): \(result.summary)")
                    }
                    return
                }
                if sawActivity && idleFor > 3.0 {
                    log.notice("Hold: dictation finished without new text; not pressing Enter")
                    return
                }
            case .unavailable(let detail):
                log.notice("Hold: cannot read the pane (\(detail, privacy: .public)); not pressing Enter")
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        log.notice("Hold: no new text in the prompt within \(self.enterTimeout) s; not pressing Enter")
    }

    /// Logs what the app sees on screen when it changes: the state, the
    /// footer text and the prompt length. Never the prompt text itself.
    private func logSnapshot(_ snapshot: PaneSnapshot, context: String, last: inout String) {
        let promptInfo = snapshot.prompt.map { "\($0.count) chars" } ?? "not found"
        let line = "state=\(snapshot.state) prompt=\(promptInfo) footer=\(snapshot.footer)"
        guard line != last else { return }
        last = line
        log.notice("\(context, privacy: .public): \(line, privacy: .public)")
    }

    // MARK: Helpers

    /// Polls the pane until `predicate` holds or the timeout passes.
    private func waitForState(
        _ client: TmuxClient, timeout: TimeInterval, _ predicate: (PaneVoiceState) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if predicate(client.paneVoiceState()) { return true }
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    private func notifyRecording(_ recording: Bool) {
        DispatchQueue.main.async { [weak self] in self?.onRecordingChange?(recording) }
    }

    private func reportProblem(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onProblem?(message) }
    }
}
