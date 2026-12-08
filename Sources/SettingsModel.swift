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

    @Published private(set) var sessions: [String] = []
    @Published private(set) var sessionsLoaded = false
    @Published private(set) var sessionsError: String?
    @Published private(set) var isRefreshingSessions = false

    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var notificationsAllowed: Bool?
    @Published private(set) var listenerRunning = false
    @Published private(set) var voiceMode: ClaudeVoiceMode = .notConfigured
    @Published private(set) var voiceCommandCopied = false

    @Published private(set) var isCapturingHotkey = false
    @Published private(set) var captureHint: String?

    let soundOptions = SoundCatalog.options
    static let voiceCommand = "/voice tap"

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
            soundVolume: min(max(soundVolume, 0), 1))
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
    var inputMonitoringReady: Bool { inputMonitoringGranted || (hotkey.isModifier && listenerRunning) }
    var inputMonitoringRequired: Bool { hotkey.isModifier }
    var accessibilityRequired: Bool { !hotkey.isModifier }

    var readinessProblems: Int {
        var count = 0
        if inputMonitoringRequired && !inputMonitoringReady { count += 1 }
        if accessibilityRequired && !accessibilityGranted { count += 1 }
        if !isTargetRunning { count += 1 }
        if voiceMode != .tap { count += 1 }
        return count
    }

    var voiceModeDetail: String {
        switch voiceMode {
        case .tap: return "Voice mode is tap."
        case .otherMode(let mode): return "Voice mode is \(mode); it needs to be tap."
        case .disabled: return "Voice dictation is turned off."
        case .notConfigured: return "No voice mode is set."
        case .unreadable: return "Could not read ~/.claude/settings.json."
        }
    }

    func refreshVoiceMode() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let mode = ClaudeVoiceSettings.read()
            DispatchQueue.main.async { self?.voiceMode = mode }
        }
    }

    func copyVoiceCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.voiceCommand, forType: .string)
        voiceCommandCopied = true
        copiedResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.voiceCommandCopied = false }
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
