import AppKit

// Menu-bar only app: LSUIElement in Info.plist hides the Dock icon, and the
// accessory policy keeps it that way even if launched without the bundle.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
