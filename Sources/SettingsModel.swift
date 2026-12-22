import AppKit
import ApplicationServices
import Combine
import UserNotifications

/// State behind the Settings window. Every edit is saved to UserDefaults and
/// pushed to the app through `onChange` right away.
final class SettingsModel: ObservableObject {
    @Published var hotkey: Hotkey {
        didSet { if hotkey != oldValue { settingsDidChange() } }
    }
    @Published var tmuxTarget: String {
        didSet { if tmuxTarget != oldValue { settingsDidChange() } }
    }
    @Published var minHoldSeconds: Double {
        didSet { if minHoldSeconds != oldValue { settingsDidChange() } }
    }
    @Published var tmuxPath: String {
        didSet { if tmuxPath != oldValue { settingsDidChange() } }
    }
    @Published var tmuxSocketName: String {
        didSet { if tmuxSocketName != oldValue { settingsDidChange() } }
    }
    @Published var soundEnabled: Bool {
        didSet { if soundEnabled != oldValue { settingsDidChange() } }
    }
    @Published var startSound: String {
        didSet { if startSound != oldValue { settingsDidChange() } }
    }
    @Published var stopSound: String {
        didSet { if stopSound != oldValue { settingsDidChange() } }
    }
    @Published var soundVolume: Double {
        didSet { if soundVolume != oldValue { settingsDidChange() } }
    }
    @Published var minStartStopGap: Double {
        didSet { if minStartStopGap != oldValue { settingsDidChange() } }
    }
    @Published var checkPaneState: Bool {
        didSet { if checkPaneState != oldValue { settingsDidChange() } }
    }
    @Published var holdRepeatInterval: Double {
        didSet { if holdRepeatInterval != oldValue { settingsDidChange() } }
    }
    @Published var mouseChordEnabled: Bool {
        didSet { if mouseChordEnabled != oldValue { settingsDidChange() } }
    }

    @Published private(set) var sessions: [String] = []
    @Published private(set) var sessionsLoaded = false
    @Published private(set) var sessionsError: String?
    @Published private(set) var isRefreshingSessions = false

    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var notificationsAllowed: Bool?
    @Published private(set) var listenerRunning = false
    @Published private(set) var voiceConfig = ClaudeVoiceConfig(mode: .disabled, autoSubmit: false)
    /// The command most recently copied ("/voice tap" or "/voice hold"), shown as "Copied".
    @Published private(set) var copiedCommand: String?

    @Published private(set) var isCapturingHotkey = false
    @Published private(set) var captureHint: String?

    let soundOptions = SoundCatalog.options

    /// Called with the new settings after every change.
    var onChange: ((AppSettings) -> Void)?
    /// Called when hotkey capture starts (true) or ends (false), so the app can
    /// pause push-to-talk while the user presses keys to record a new hotkey.
    var onCaptureStateChange: ((Bool) -> Void)?
    /// Reports whether the global key listener is currently running.
    var listenerRunningProvider: (() -> Bool)?

    private let defaults: UserDefaults
    private var captureMonitor: Any?
    private var captureCandidate: Hotkey?
    private var copiedResetWork: DispatchWorkItem?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let settings = SettingsStorage.load(from: defaults)
        hotkey = settings.hotkey
        tmuxTarget = settings.tmuxTarget
        minHoldSeconds = settings.minHoldSeconds
        tmuxPath = settings.tmuxPath
        tmuxSocketName = settings.tmuxSocketName
        soundEnabled = settings.soundEnabled
        startSound = settings.startSound
        stopSound = settings.stopSound
        soundVolume = settings.soundVolume
        minStartStopGap = settings.minStartStopGap
        checkPaneState = settings.checkPaneState
        holdRepeatInterval = settings.holdRepeatInterval
        mouseChordEnabled = settings.mouseChordEnabled
        voiceConfig = ClaudeVoiceSettings.read()
    }

    var settings: AppSettings {
        AppSettings(
            hotkey: hotkey,
            tmuxTarget: tmuxTarget.trimmingCharacters(in: .whitespacesAndNewlines),
            minHoldSeconds: AppSettings.clampHold(minHoldSeconds),
            tmuxPath: tmuxPath.trimmingCharacters(in: .whitespacesAndNewlines),
            tmuxSocketName: tmuxSocketName.trimmingCharacters(in: .whitespacesAndNewlines),
            soundEnabled: soundEnabled,
            startSound: startSound,
            stopSound: stopSound,
            soundVolume: min(max(soundVolume, 0), 1),
            minStartStopGap: AppSettings.clampGap(minStartStopGap),
            checkPaneState: checkPaneState,
            holdRepeatInterval: AppSettings.clampRepeat(holdRepeatInterval),
            mouseChordEnabled: mouseChordEnabled)
    }

    private func settingsDidChange() {
        SettingsStorage.save(settings, to: defaults)
        onChange?(settings)
    }

    func resetToDefaults() {
        let d = AppSettings.defaults
        hotkey = d.hotkey
        tmuxTarget = d.tmuxTarget
        minHoldSeconds = d.minHoldSeconds
        tmuxPath = d.tmuxPath
        tmuxSocketName = d.tmuxSocketName
        soundEnabled = d.soundEnabled
        startSound = d.startSound
        stopSound = d.stopSound
        soundVolume = d.soundVolume
        minStartStopGap = d.minStartStopGap
        checkPaneState = d.checkPaneState
        holdRepeatInterval = d.holdRepeatInterval
        mouseChordEnabled = d.mouseChordEnabled
    }

    /// Refreshes everything the readiness checklist shows.
    func refreshAll() {
        refreshPermissionStatus()
        refreshSessions()
        refreshVoiceMode()
    }

    // MARK: - Readiness

    /// Input Monitoring is what a modifier hotkey needs. Accessibility also
    /// works for a listen-only tap, so a running listener counts as ready.
    var inputMonitoringReady: Bool { inputMonitoringGranted || (inputMonitoringRequired && listenerRunning) }
    var inputMonitoringRequired: Bool { !accessibilityRequired }
    var accessibilityRequired: Bool { settings.needsAccessibility }

    var readinessProblems: Int {
        var count = 0
        if inputMonitoringRequired && !inputMonitoringReady { count += 1 }
        if accessibilityRequired && !accessibilityGranted { count += 1 }
        if !isTargetRunning { count += 1 }
        if !voiceConfig.mode.isUsable { count += 1 }
        return count
    }

    /// Short name of the detected mode for the UI.
    var voiceModeName: String {
        switch voiceConfig.mode {
        case .tap: return "Tap"
        case .hold: return "Hold"
        case .disabled: return "Off"
        case .otherMode(let mode): return "Unknown (\(mode))"
        case .unreadable: return "Unknown"
        }
    }

    var voiceModeDetail: String {
        switch voiceConfig.mode {
        case .tap:
            return "Claude Code uses tap mode, so the app sends a start Space and a stop Space."
        case .hold:
            return voiceConfig.autoSubmit
                ? "Claude Code uses hold mode with auto-submit, so the app repeats Space while you hold the key."
                : "Claude Code uses hold mode, so the app repeats Space while you hold the key and presses Enter when the transcript is in."
        case .disabled:
            return "Voice mode is off. Type `/voice tap` or `/voice hold` in Claude Code."
        case .otherMode(let mode):
            return "Voice mode \"\(mode)\" is not supported. Type `/voice tap` or `/voice hold` in Claude Code."
        case .unreadable:
            return "Could not read ~/.claude/settings.json. Type `/voice tap` or `/voice hold` in Claude Code."
        }
    }

    func refreshVoiceMode() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let config = ClaudeVoiceSettings.read()
            DispatchQueue.main.async {
                guard let self, self.voiceConfig != config else { return }
                self.voiceConfig = config
            }
        }
    }

    func copyCommand(_ command: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        copiedCommand = command
        copiedResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copiedCommand = nil }
        copiedResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    // MARK: - Sounds

    func previewSound(_ id: String) {
        SoundPlayer.shared.play(id, volume: soundVolume)
    }

    // MARK: - tmux sessions

    var isTargetValid: Bool { TmuxClient.isValidTarget(tmuxTarget) }

    /// Session part of the target (before any ":window.pane").
    var targetSessionName: String {
        let trimmed = tmuxTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? trimmed
        return session.hasPrefix("=") ? String(session.dropFirst()) : session
    }

    var isTargetRunning: Bool { sessions.contains(targetSessionName) }

    /// Picker entries: the live sessions plus the current target if it is not running.
    var sessionChoices: [String] {
        let target = tmuxTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty || sessions.contains(target) { return sessions }
        return [target] + sessions
    }

    func refreshSessions() {
        guard !isRefreshingSessions else { return }
        isRefreshingSessions = true
        let client = TmuxClient(
            executablePath: settings.tmuxPath, socketName: settings.tmuxSocketName, target: settings.tmuxTarget)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = client.listSessions()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRefreshingSessions = false
                self.sessionsLoaded = true
                switch result {
                case .success(let names):
                    self.sessions = names
                    self.sessionsError = names.isEmpty ? "No tmux sessions are running." : nil
                case .failure(let error):
                    self.sessions = []
                    self.sessionsError = error.message
                }
            }
        }
    }

    // MARK: - Permissions

    func refreshPermissionStatus() {
        inputMonitoringGranted = CGPreflightListenEventAccess()
        accessibilityGranted = AXIsProcessTrusted()
        listenerRunning = listenerRunningProvider?() ?? false
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async { self?.notificationsAllowed = allowed }
        }
    }

    func openInputMonitoringSettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    func openAccessibilitySettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? "local.ClaudeVoiceAnywhere"
        openURL("x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
    }

    private func openURL(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }

    // MARK: - Hotkey capture

    func beginHotkeyCapture() {
        guard !isCapturingHotkey else { return }
        isCapturingHotkey = true
        captureHint = nil
        captureCandidate = nil
        onCaptureStateChange?(true)
        // A local monitor only sees keys while the Settings window is focused,
        // and needs no extra permission. Returning nil swallows the key.
        captureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            [weak self] event in
            guard let self else { return event }
            self.handleCaptureEvent(event)
            return nil
        }
    }

    func cancelHotkeyCapture() {
        endHotkeyCapture()
    }

    private func endHotkeyCapture() {
        if let captureMonitor { NSEvent.removeMonitor(captureMonitor) }
        captureMonitor = nil
        captureCandidate = nil
        guard isCapturingHotkey else { return }
        isCapturingHotkey = false
        onCaptureStateChange?(false)
    }

    private func finishCapture(with newHotkey: Hotkey) {
        // Set the hotkey first; ending the capture then restarts the listener
        // with the new key.
        hotkey = newHotkey
        captureHint = nil
        endHotkeyCapture()
    }

    private func handleCaptureEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            // A modifier counts once it is pressed and released on its own.
            guard let modifier = Hotkey.from(keyCode: event.keyCode),
                case .modifier(let mask, _) = modifier.kind
            else { return }
            let raw = event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue)
            if raw & mask != 0 {
                let otherModifiers = raw & Hotkey.allDeviceModifierBits & ~mask
                captureCandidate = (otherModifiers == 0 && captureCandidate == nil) ? modifier : nil
            } else if captureCandidate == modifier {
                finishCapture(with: modifier)
            }

        case .keyDown:
            if event.isARepeat { return }
            if captureCandidate != nil {
                // Modifier + key is a combination, which is not supported.
                captureCandidate = nil
                captureHint = "Key combinations are not supported. Press and release one key on its own."
                return
            }
            if event.keyCode == 53 {  // Escape
                endHotkeyCapture()
                return
            }
            if let key = Hotkey.from(keyCode: event.keyCode), !key.isModifier {
                finishCapture(with: key)
            } else {
                captureHint = "That key types text. Use a single modifier (e.g. right ⌥) or F1–F20."
            }

        default:
            break
        }
    }
}
