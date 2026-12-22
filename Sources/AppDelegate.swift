import AppKit
import ApplicationServices
import os

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let log = Logger(subsystem: "local.ClaudeVoiceAnywhere", category: "app")
    private let notifier = Notifier()

    private var statusItem: NSStatusItem!
    private var model: SettingsModel!
    private var settingsWindow: SettingsWindowController!
    private var controller: PushToTalkController!
    private var monitor: HotkeyMonitor?
    private var retryTimer: Timer?
    private var problemResetTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    private var didRequestPermission = false
    private var permissionGranted = false
    private var capturingHotkey = false
    private var menuIsOpen = false

    private var isRecording = false
    private var showingProblem = false
    private var lastProblem: String?

    private var settings: AppSettings { model.settings }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A menu-bar app has no windows most of the time; without this, macOS
        // may treat it as idle and quietly terminate it.
        ProcessInfo.processInfo.disableAutomaticTermination("Push-to-talk listener must keep running")
        ProcessInfo.processInfo.disableSuddenTermination()
        installTerminationSignalHandlers()
        notifier.setUp()

        if let message = SettingsStorage.importLegacyConfigIfNeeded(into: .standard) {
            log.notice("\(message, privacy: .public)")
        }
        model = SettingsModel()
        model.onChange = { [weak self] newSettings in self?.apply(newSettings) }
        model.onCaptureStateChange = { [weak self] capturing in self?.setCapturingHotkey(capturing) }
        model.listenerRunningProvider = { [weak self] in self?.isListening ?? false }
        settingsWindow = SettingsWindowController(model: model)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        controller = PushToTalkController(tmux: makeTmuxClient(settings), minHoldSeconds: settings.minHoldSeconds)
        controller.minStartStopGap = settings.minStartStopGap
        controller.checkPaneState = settings.checkPaneState
        controller.holdRepeatInterval = settings.holdRepeatInterval
        controller.onRecordingChange = { [weak self] recording in
            guard let self else { return }
            self.isRecording = recording
            self.updateIcon()
            self.playFeedback(started: recording)
        }
        controller.onProblem = { [weak self] message in self?.showProblem(message) }

        startMonitor()
        updateIcon()
        log.notice(
            "Started. Target \(self.settings.tmuxTarget, privacy: .public), hotkey \(self.settings.hotkey.name, privacy: .public)")

        // First run or missing permission: show the window so the status and
        // the System Settings buttons are right there, without stealing focus.
        if !permissionGranted {
            settingsWindow.show(activate: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // If a recording was started, always send the stop Space before exiting.
        controller?.finishNow()
        monitor?.stop()
    }

    /// `open` on the running app (or launching it again from Finder/Spotlight)
    /// shows Settings instead of leaving a windowless app in front.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    /// Safety net: a menu-bar app that becomes active without a window would
    /// receive the user's keystrokes and make macOS beep on every key. Hand
    /// focus back unless the Settings window is what is in front.
    func applicationDidBecomeActive(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, NSApp.isActive, !self.menuIsOpen, !self.settingsWindow.isVisible else { return }
            self.log.notice("Became active without a window; handing focus back")
            NSApp.hide(nil)
        }
    }

    /// Routes SIGTERM/SIGINT (e.g. `pkill`) through the normal quit path so
    /// applicationWillTerminate still sends a pending stop Space.
    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Settings

    private func makeTmuxClient(_ settings: AppSettings) -> TmuxClient {
        TmuxClient(
            executablePath: settings.tmuxPath, socketName: settings.tmuxSocketName, target: settings.tmuxTarget)
    }

    /// Applies edited settings immediately; re-registers the hotkey if it changed.
    private func apply(_ newSettings: AppSettings) {
        controller.tmux = makeTmuxClient(newSettings)
        controller.minHoldSeconds = newSettings.minHoldSeconds
        controller.minStartStopGap = newSettings.minStartStopGap
        controller.checkPaneState = newSettings.checkPaneState
        controller.holdRepeatInterval = newSettings.holdRepeatInterval
        if !capturingHotkey,
            monitor?.hotkey != newSettings.hotkey || monitor?.mouseChordEnabled != newSettings.mouseChordEnabled
        {
            controller.finishNow()
            didRequestPermission = false
            startMonitor()
            log.notice(
                "Hotkey is \(newSettings.hotkey.name, privacy: .public), mouse chord \(newSettings.mouseChordEnabled)")
        }
        updateIcon()
    }

    /// Pauses push-to-talk while the Settings window records a new hotkey, so
    /// pressing the key there does not send Spaces.
    private func setCapturingHotkey(_ capturing: Bool) {
        capturingHotkey = capturing
        if capturing {
            controller.finishNow()
            stopRetryTimer()
            monitor?.stop()
            monitor = nil
        } else {
            didRequestPermission = false
            startMonitor()
        }
        model.refreshPermissionStatus()
        updateIcon()
    }

    @objc private func openSettings() {
        settingsWindow.show()
    }

    /// Start/stop click. Only called when a Space was actually sent, so a
    /// too-short press or a chord stays silent.
    private func playFeedback(started: Bool) {
        let current = settings
        guard current.soundEnabled else { return }
        SoundPlayer.shared.play(started ? current.startSound : current.stopSound, volume: current.soundVolume)
    }

    // MARK: - Event tap / permissions

    /// macOS may create the tap even without permission and then simply not
    /// deliver key events, so tap creation alone proves nothing. Check the
    /// privacy grant itself. A listen-only tap works with Input Monitoring or
    /// Accessibility; an active tap needs Accessibility.
    private var hasRequiredPermission: Bool {
        AXIsProcessTrusted() || (!settings.needsAccessibility && CGPreflightListenEventAccess())
    }

    private var isListening: Bool {
        !capturingHotkey && permissionGranted && (monitor?.isRunning ?? false)
    }

    private func startMonitor() {
        guard !capturingHotkey else { return }
        monitor?.stop()
        let newMonitor = HotkeyMonitor(
            hotkey: settings.hotkey, mouseChordEnabled: settings.mouseChordEnabled)
        newMonitor.onEvent = { [weak self] event in self?.controller.handle(event) }
        monitor = newMonitor

        permissionGranted = hasRequiredPermission
        log.notice(
            "Permissions: inputMonitoring=\(CGPreflightListenEventAccess()) accessibility=\(AXIsProcessTrusted())")
        if !permissionGranted {
            requestPermissionsOnce()
        }

        let started = newMonitor.start()
        if started, permissionGranted {
            stopRetryTimer()
            log.notice("Event tap running")
        } else {
            log.notice("Waiting for permission (tap created: \(started))")
            startRetryTimer()
        }
        updateIcon()
    }

    /// Asks macOS once to list the app in the privacy pane. The user still has
    /// to switch it on in System Settings.
    private func requestPermissionsOnce() {
        guard !didRequestPermission else { return }
        didRequestPermission = true
        if !settings.needsAccessibility {
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    private func startRetryTimer() {
        guard retryTimer == nil else { return }
        let timer = Timer(
            timeInterval: 2.0, target: self, selector: #selector(retryStartMonitor), userInfo: nil,
            repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func stopRetryTimer() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    @objc private func retryStartMonitor() {
        guard !capturingHotkey, let monitor else { return }
        if !permissionGranted, hasRequiredPermission {
            // The permission just arrived: recreate the tap so it is created
            // with access instead of reusing one made before the grant.
            monitor.stop()
            permissionGranted = true
        }
        if !monitor.isRunning {
            monitor.start()
        }
        if monitor.isRunning, permissionGranted {
            stopRetryTimer()
            log.notice("Event tap running after permission was granted")
        }
        updateIcon()
    }

    // MARK: - Status icon

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let state: StatusIcons.State
        if isRecording {
            state = .recording
        } else if showingProblem {
            state = .problem
        } else if !isListening && !capturingHotkey {
            state = .needsPermission
        } else {
            state = .idle
        }
        if let image = StatusIcons.image(for: state) {
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = StatusIcons.fallbackTitle(for: state)
        }
        button.toolTip = "Claude Voice Anywhere: hold \(settings.triggerName) and speak to send to \(settings.tmuxTarget)"
    }

    private func showProblem(_ message: String) {
        lastProblem = message
        notifier.post(title: "Claude Voice Anywhere", body: message, identifier: "tmux-problem")
        showingProblem = true
        updateIcon()
        problemResetTimer?.invalidate()
        let timer = Timer(
            timeInterval: 3.0, target: self, selector: #selector(clearProblemIcon), userInfo: nil,
            repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        problemResetTimer = timer
    }

    @objc private func clearProblemIcon() {
        showingProblem = false
        updateIcon()
    }

    // MARK: - Menu

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = settings

        menu.addItem(disabledItem("Target: \(current.tmuxTarget)"))
        // The mode follows Claude Code's own voice setting (read-only).
        let voice = ClaudeVoiceSettings.read()
        let modeText: String
        switch voice.mode {
        case .tap: modeText = "Mode: Tap (from Claude Code)"
        case .hold: modeText = "Mode: Hold (from Claude Code)"
        default: modeText = "Mode: voice is off in Claude Code"
        }
        menu.addItem(disabledItem(modeText))
        let hold =
            current.minHoldSeconds <= 0
            ? "starts immediately" : "≥ \(String(format: "%.1f", current.minHoldSeconds)) s"
        menu.addItem(disabledItem("Hotkey: hold \(current.triggerName) (\(hold))"))

        if isRecording {
            menu.addItem(disabledItem("Status: recording…"))
        } else if isListening {
            menu.addItem(disabledItem("Status: ready"))
        } else {
            let needed = current.needsAccessibility ? "Accessibility" : "Input Monitoring"
            menu.addItem(disabledItem("Status: waiting for \(needed) permission"))
        }
        if let lastProblem {
            menu.addItem(disabledItem("Last problem: \(lastProblem)"))
        }

        menu.addItem(.separator())
        menu.addItem(actionItem("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }
}
