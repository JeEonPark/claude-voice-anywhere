import AppKit
import ApplicationServices
import os

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let log = Logger(subsystem: "local.ClaudeVoiceAnywhere", category: "app")
    private let notifier = Notifier()

    private var statusItem: NSStatusItem!
    private var config = AppConfig.defaults
    private var configWarnings: [String] = []
    private var controller: PushToTalkController!
    private var monitor: HotkeyMonitor?
    private var retryTimer: Timer?
    private var problemResetTimer: Timer?
    private var didRequestPermission = false

    private var isRecording = false
    private var showingProblem = false
    private var lastProblem: String?

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        notifier.setUp()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        applyConfig(ConfigStore.load())
        controller = PushToTalkController(tmux: makeTmuxClient(), minHoldSeconds: config.minHoldSeconds)
        controller.onRecordingChange = { [weak self] recording in
            self?.isRecording = recording
            self?.updateIcon()
        }
        controller.onProblem = { [weak self] message in self?.showProblem(message) }

        startMonitor()
        updateIcon()
        log.notice("Started. Target \(self.config.tmuxTarget, privacy: .public), hotkey \(self.config.hotkey.displayName, privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // If a recording was started, always send the stop Space before exiting.
        controller?.finishNow()
        monitor?.stop()
    }

    // MARK: - Config

    private func applyConfig(_ loaded: (config: AppConfig, warnings: [String])) {
        config = loaded.config
        configWarnings = loaded.warnings
        for warning in configWarnings {
            log.error("Config: \(warning, privacy: .public)")
        }
        if !configWarnings.isEmpty {
            notifier.post(
                title: "Claude Voice Anywhere config",
                body: configWarnings.joined(separator: "\n"),
                identifier: "config-warning")
        }
    }

    private func makeTmuxClient() -> TmuxClient {
        TmuxClient(
            executablePath: config.tmuxPath, socketName: config.tmuxSocketName, target: config.tmuxTarget)
    }

    @objc private func reloadConfig() {
        controller.finishNow()
        isRecording = false
        applyConfig(ConfigStore.load())
        controller.tmux = makeTmuxClient()
        controller.minHoldSeconds = config.minHoldSeconds

        monitor?.stop()
        monitor = nil
        didRequestPermission = false
        startMonitor()
        updateIcon()
        log.notice("Config reloaded")
    }

    @objc private func openConfig() {
        do {
            try ConfigStore.ensureFileExists()
        } catch {
            showProblem("Could not create config file: \(error.localizedDescription)")
            return
        }
        let url = ConfigStore.fileURL
        if !NSWorkspace.shared.open(url) {
            // No app is registered for .json; fall back to TextEdit.
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - Event tap / permissions

    private func startMonitor() {
        let newMonitor = HotkeyMonitor(hotkey: config.hotkey)
        newMonitor.onEvent = { [weak self] event in self?.controller.handle(event) }
        monitor = newMonitor

        if newMonitor.start() {
            stopRetryTimer()
            log.notice("Event tap running")
        } else {
            log.notice("Event tap refused; waiting for permission")
            requestPermissionsOnce()
            startRetryTimer()
        }
        updateIcon()
    }

    /// Asks macOS once to list the app in the privacy panes. The user still has
    /// to switch it on in System Settings.
    private func requestPermissionsOnce() {
        guard !didRequestPermission else { return }
        didRequestPermission = true
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        if monitor?.needsAccessibility == true {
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
        guard let monitor else { return }
        if monitor.start() {
            stopRetryTimer()
            log.notice("Event tap running after permission was granted")
            updateIcon()
        }
    }

    @objc private func openInputMonitoringSettings() {
        openPrivacyPane("Privacy_ListenEvent")
    }

    @objc private func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Status icon

    private var permissionMissing: Bool { !(monitor?.isRunning ?? false) }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let state: StatusIcons.State
        if isRecording {
            state = .recording
        } else if showingProblem {
            state = .problem
        } else if permissionMissing {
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
        button.toolTip = "Claude Voice Anywhere: hold \(config.hotkey.displayName) to talk to \(config.tmuxTarget)"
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(disabledItem("Target: \(config.tmuxTarget)"))
        let holdText = String(format: "%.2g", config.minHoldSeconds)
        menu.addItem(disabledItem("Hotkey: hold \(config.hotkey.displayName) (≥ \(holdText) s)"))

        if permissionMissing {
            let needed = config.hotkey.isModifier ? "Input Monitoring" : "Accessibility"
            menu.addItem(disabledItem("Status: waiting for \(needed) permission"))
            if config.hotkey.isModifier {
                menu.addItem(actionItem("Open Input Monitoring Settings…", #selector(openInputMonitoringSettings)))
            } else {
                menu.addItem(actionItem("Open Accessibility Settings…", #selector(openAccessibilitySettings)))
            }
        } else {
            menu.addItem(disabledItem(isRecording ? "Status: recording…" : "Status: ready"))
        }

        if let lastProblem {
            menu.addItem(disabledItem("Last problem: \(lastProblem)"))
        }
        for warning in configWarnings {
            menu.addItem(disabledItem("Config: \(warning)"))
        }

        menu.addItem(.separator())
        menu.addItem(actionItem("Open config", #selector(openConfig), key: ","))
        menu.addItem(actionItem("Reload config", #selector(reloadConfig), key: "r"))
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
