import AppKit

/// Menu-bar images. Idle/warning states are monochrome template images that
/// follow light/dark menu bars; the recording state is a filled red mic so it
/// is obvious at a glance.
enum StatusIcons {
    enum State {
        case idle
        case recording
        case needsPermission
        case problem
    }

    private static let baseConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)

    static func image(for state: State) -> NSImage? {
        switch state {
        case .idle:
            return template("mic", description: "Claude Voice Anywhere: idle")
        case .needsPermission:
            return template("mic.slash", description: "Claude Voice Anywhere: permission needed")
        case .problem:
            return template("exclamationmark.triangle", description: "Claude Voice Anywhere: problem")
        case .recording:
            let config = baseConfig.applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
            guard
                let image = NSImage(
                    systemSymbolName: "mic.fill", accessibilityDescription: "Claude Voice Anywhere: recording"
                )?.withSymbolConfiguration(config)
            else { return nil }
            image.isTemplate = false
            return image
        }
    }

    /// Text fallback in case a symbol is unavailable on this macOS version.
    static func fallbackTitle(for state: State) -> String {
        switch state {
        case .idle: return "CVA"
        case .recording: return "● REC"
        case .needsPermission: return "CVA?"
        case .problem: return "CVA!"
        }
    }

    private static func template(_ name: String, description: String) -> NSImage? {
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
                .withSymbolConfiguration(baseConfig)
        else { return nil }
        image.isTemplate = true
        return image
    }
}
