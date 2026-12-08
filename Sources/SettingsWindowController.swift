import AppKit
import SwiftUI

/// Owns the Settings window. A menu-bar app has no other windows, so when
/// this one closes the app hands focus back to the previous app; otherwise
/// keystrokes would land in a windowless app and macOS would beep.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?
    private var statusTimer: Timer?

    init(model: SettingsModel) {
        self.model = model
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Shows the window. With `activate: false` (used at launch) it appears
    /// without taking focus, so whatever the user is typing keeps going to the
    /// app they are in and never lands in a settings field.
    func show(activate: Bool = true) {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            hosting.sizingOptions = [.preferredContentSize]
            let newWindow = NSWindow(contentViewController: hosting)
            newWindow.title = "Claude Voice Anywhere Settings"
            newWindow.styleMask = [.titled, .closable, .miniaturizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.delegate = self
            newWindow.center()
            window = newWindow
        }
        model.refreshAll()
        startStatusTimer()

        guard let window else { return }
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else {
            window.orderFrontRegardless()
        }
        // Do not pre-select a text field: edits apply immediately, so stray
        // keystrokes must not change the target. The user clicks a field to edit.
        DispatchQueue.main.async { window.makeFirstResponder(nil) }
    }

    func close() {
        window?.close()
    }

    // Keep the readiness checklist fresh while the window is open, so granting
    // a permission or running `/voice tap` shows up without a reload.
    // Permissions every 1.5 s; tmux sessions and the voice mode every 4.5 s.
    private var statusTicks = 0

    private func startStatusTimer() {
        guard statusTimer == nil else { return }
        let timer = Timer(
            timeInterval: 1.5, target: self, selector: #selector(statusTimerFired), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    @objc private func statusTimerFired() {
        model.refreshPermissionStatus()
        statusTicks += 1
        if statusTicks % 3 == 0 {
            model.refreshSessions()
            model.refreshVoiceMode()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Never keep recording keys once the window is not focused.
        model.cancelHotkeyCapture()
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelHotkeyCapture()
        statusTimer?.invalidate()
        statusTimer = nil
        // Give focus back to the app the user was in.
        DispatchQueue.main.async { NSApp.hide(nil) }
    }
}
