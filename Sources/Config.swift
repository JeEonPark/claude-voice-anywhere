import CoreGraphics
import Foundation

/// A push-to-talk key. Either a modifier key used on its own (detected via
/// flagsChanged events) or a dedicated regular key such as F13 (detected via
/// keyDown/keyUp).
struct Hotkey: Equatable {
    enum Kind: Equatable {
        /// `deviceMask` is the device-dependent bit that tells left and right
        /// variants apart; `genericFlag` is the device-independent flag.
        case modifier(deviceMask: UInt64, genericFlag: CGEventFlags)
        case key
    }

    let keyCode: CGKeyCode
    let kind: Kind
    /// Stable identifier, e.g. "rightOption" or "f13".
    let name: String
    /// Label shown in the UI, e.g. "Right ⌥ Option".
    let displayName: String

    var isModifier: Bool {
        if case .modifier = kind { return true }
        return false
    }

    // Device-dependent modifier bits (from IOKit's NX_DEVICE*KEYMASK).
    static let deviceLeftControl: UInt64 = 0x0000_0001
    static let deviceLeftShift: UInt64 = 0x0000_0002
    static let deviceRightShift: UInt64 = 0x0000_0004
    static let deviceLeftCommand: UInt64 = 0x0000_0008
    static let deviceRightCommand: UInt64 = 0x0000_0010
    static let deviceLeftOption: UInt64 = 0x0000_0020
    static let deviceRightOption: UInt64 = 0x0000_0040
    static let deviceRightControl: UInt64 = 0x0000_2000
    static let allDeviceModifierBits: UInt64 =
        deviceLeftControl | deviceLeftShift | deviceRightShift | deviceLeftCommand
        | deviceRightCommand | deviceLeftOption | deviceRightOption | deviceRightControl

    private static func modifier(
        _ keyCode: CGKeyCode, _ mask: UInt64, _ flag: CGEventFlags, _ name: String, _ display: String
    ) -> Hotkey {
        Hotkey(keyCode: keyCode, kind: .modifier(deviceMask: mask, genericFlag: flag), name: name, displayName: display)
    }

    static let rightOption = modifier(61, deviceRightOption, .maskAlternate, "rightOption", "Right ⌥ Option")

    static let modifierKeys: [Hotkey] = [
        rightOption,
        modifier(58, deviceLeftOption, .maskAlternate, "leftOption", "Left ⌥ Option"),
        modifier(54, deviceRightCommand, .maskCommand, "rightCommand", "Right ⌘ Command"),
        modifier(55, deviceLeftCommand, .maskCommand, "leftCommand", "Left ⌘ Command"),
        modifier(62, deviceRightControl, .maskControl, "rightControl", "Right ⌃ Control"),
        modifier(59, deviceLeftControl, .maskControl, "leftControl", "Left ⌃ Control"),
        modifier(60, deviceRightShift, .maskShift, "rightShift", "Right ⇧ Shift"),
        modifier(56, deviceLeftShift, .maskShift, "leftShift", "Left ⇧ Shift"),
        modifier(63, CGEventFlags.maskSecondaryFn.rawValue, .maskSecondaryFn, "fn", "fn (🌐 Globe)"),
    ]

    /// Regular keys allowed as a hotkey. Only keys that do not type text,
    /// because a regular hotkey is swallowed system-wide while the app runs.
    static let regularKeys: [Hotkey] = {
        let functionKeyCodes: [CGKeyCode] = [
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1–F12
            105, 107, 113, 106, 64, 79, 80, 90,  // F13–F20
        ]
        var keys = functionKeyCodes.enumerated().map { index, code in
            Hotkey(keyCode: code, kind: .key, name: "f\(index + 1)", displayName: "F\(index + 1)")
        }
        keys.append(Hotkey(keyCode: 104, kind: .key, name: "jisKana", displayName: "かな (JIS Kana)"))
        keys.append(Hotkey(keyCode: 102, kind: .key, name: "jisEisu", displayName: "英数 (JIS Eisu)"))
        return keys
    }()

    /// Looks up an allowed hotkey by virtual key code.
    static func from(keyCode: CGKeyCode) -> Hotkey? {
        modifierKeys.first { $0.keyCode == keyCode } ?? regularKeys.first { $0.keyCode == keyCode }
    }

    private static let aliases: [String: String] = [
        "rightalt": "rightoption", "rightopt": "rightoption",
        "leftalt": "leftoption", "leftopt": "leftoption",
        "rightcmd": "rightcommand", "leftcmd": "leftcommand",
        "rightctrl": "rightcontrol", "leftctrl": "leftcontrol",
        "function": "fn", "globe": "fn",
    ]

    /// Parses names such as "rightOption", "right_option", "F13" or
    /// "keyCode:105" (used when importing the old JSON config).
    static func parse(_ raw: String) -> Hotkey? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("keycode:") {
            let number = lower.dropFirst("keycode:".count).trimmingCharacters(in: .whitespaces)
            guard let code = UInt16(number) else { return nil }
            return from(keyCode: code)
        }
        var key = lower.filter { $0.isLetter || $0.isNumber }
        key = aliases[key] ?? key
        return (modifierKeys + regularKeys).first { $0.name.lowercased() == key }
    }
}

/// The user's settings. Persisted in UserDefaults by `SettingsStorage`.
struct AppSettings: Equatable {
    var hotkey: Hotkey
    var tmuxTarget: String
    var minHoldSeconds: Double
    var tmuxPath: String
    /// Optional `tmux -L` socket name; empty means the default tmux server.
    var tmuxSocketName: String
    /// Feedback sounds played when the start / stop Space has been sent.
    var soundEnabled: Bool
    var startSound: String
    var stopSound: String
    /// 0...1
    var soundVolume: Double
    /// Minimum time between the start and the stop Space, so a quick tap
    /// cannot stop Claude Code before its recording has settled.
    var minStartStopGap: Double
    /// Read Claude Code's footer (tmux capture-pane, read-only) to stay in
    /// sync with its dictation state.
    var checkPaneState: Bool
    /// Hold mode: seconds between repeated Spaces while the hotkey is held.
    var holdRepeatInterval: Double
    /// Pressing two extra mouse buttons together works like the hotkey.
    var mouseChordEnabled: Bool

    static let defaultTmuxTarget = "mykanban-secretary"
    static let defaultMinStartStopGap = 0.5
    /// At least 0.2 s: Claude Code treats a Space within 120 ms of the previous
    /// one as key repeat.
    static let minStartStopGapRange: ClosedRange<Double> = 0.2...2.0
    static let defaultHoldRepeatInterval = 0.04
    /// Claude Code ends a hold-mode recording 200 ms after the last Space.
    static let holdRepeatIntervalRange: ClosedRange<Double> = 0.02...0.15
    static let defaultMinHoldSeconds = 0.3
    /// 0 means every press starts dictation immediately.
    static let minHoldRange: ClosedRange<Double> = 0.0...1.0
    static let defaultStartSound = "synth.tick"
    static let defaultStopSound = "synth.tock"
    static let defaultSoundVolume = 0.5

    /// First tmux found in the usual install locations.
    static var defaultTmuxPath: String {
        let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    static var defaults: AppSettings {
        AppSettings(
            hotkey: .rightOption, tmuxTarget: defaultTmuxTarget, minHoldSeconds: defaultMinHoldSeconds,
            tmuxPath: defaultTmuxPath, tmuxSocketName: "",
            soundEnabled: true, startSound: defaultStartSound, stopSound: defaultStopSound,
            soundVolume: defaultSoundVolume, minStartStopGap: defaultMinStartStopGap, checkPaneState: true,
            holdRepeatInterval: defaultHoldRepeatInterval, mouseChordEnabled: true)
    }

    /// Swallowing a key or mouse button needs an active event tap, and that
    /// needs Accessibility. A modifier on its own is only listened to.
    var needsAccessibility: Bool { !hotkey.isModifier || mouseChordEnabled }

    /// What to press, for the UI.
    var triggerName: String {
        mouseChordEnabled ? "\(hotkey.displayName) or both mouse side buttons" : hotkey.displayName
    }

    static func clampHold(_ value: Double) -> Double {
        min(max(value, minHoldRange.lowerBound), minHoldRange.upperBound)
    }

    static func clampGap(_ value: Double) -> Double {
        min(max(value, minStartStopGapRange.lowerBound), minStartStopGapRange.upperBound)
    }

    static func clampRepeat(_ value: Double) -> Double {
        min(max(value, holdRepeatIntervalRange.lowerBound), holdRepeatIntervalRange.upperBound)
    }
}

/// UserDefaults persistence plus a one-time import of the old JSON config.
enum SettingsStorage {
    private enum Key {
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let tmuxTarget = "tmuxTarget"
        static let minHoldSeconds = "minHoldSeconds"
        static let tmuxPath = "tmuxPath"
        static let tmuxSocketName = "tmuxSocketName"
        static let soundEnabled = "soundEnabled"
        static let startSound = "startSound"
        static let stopSound = "stopSound"
        static let soundVolume = "soundVolume"
        static let minStartStopGap = "minStartStopGap"
        static let checkPaneState = "checkPaneState"
        static let holdRepeatInterval = "holdRepeatInterval"
        static let mouseChordEnabled = "mouseChordEnabled"
        static let legacyConfigImported = "legacyConfigImported"
    }

    /// The JSON file used by the first version of the app. Read once, then ignored.
    static var legacyConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/claude-voice-anywhere/config.json", isDirectory: false)
    }

    static func load(from defaults: UserDefaults) -> AppSettings {
        var settings = AppSettings.defaults
        if let code = defaults.object(forKey: Key.hotkeyKeyCode) as? Int,
            let keyCode = UInt16(exactly: code), let hotkey = Hotkey.from(keyCode: keyCode)
        {
            settings.hotkey = hotkey
        }
        if let target = defaults.string(forKey: Key.tmuxTarget) {
            settings.tmuxTarget = target
        }
        if let hold = defaults.object(forKey: Key.minHoldSeconds) as? Double {
            settings.minHoldSeconds = AppSettings.clampHold(hold)
        }
        if let path = defaults.string(forKey: Key.tmuxPath), !path.isEmpty {
            settings.tmuxPath = path
        }
        if let socket = defaults.string(forKey: Key.tmuxSocketName) {
            settings.tmuxSocketName = socket
        }
        if let enabled = defaults.object(forKey: Key.soundEnabled) as? Bool {
            settings.soundEnabled = enabled
        }
        if let sound = defaults.string(forKey: Key.startSound), !sound.isEmpty {
            settings.startSound = sound
        }
        if let sound = defaults.string(forKey: Key.stopSound), !sound.isEmpty {
            settings.stopSound = sound
        }
        if let volume = defaults.object(forKey: Key.soundVolume) as? Double {
            settings.soundVolume = min(max(volume, 0), 1)
        }
        if let gap = defaults.object(forKey: Key.minStartStopGap) as? Double {
            settings.minStartStopGap = AppSettings.clampGap(gap)
        }
        if let check = defaults.object(forKey: Key.checkPaneState) as? Bool {
            settings.checkPaneState = check
        }
        if let interval = defaults.object(forKey: Key.holdRepeatInterval) as? Double {
            settings.holdRepeatInterval = AppSettings.clampRepeat(interval)
        }
        if let enabled = defaults.object(forKey: Key.mouseChordEnabled) as? Bool {
            settings.mouseChordEnabled = enabled
        }
        return settings
    }

    static func save(_ settings: AppSettings, to defaults: UserDefaults) {
        defaults.set(Int(settings.hotkey.keyCode), forKey: Key.hotkeyKeyCode)
        defaults.set(settings.tmuxTarget, forKey: Key.tmuxTarget)
        defaults.set(settings.minHoldSeconds, forKey: Key.minHoldSeconds)
        defaults.set(settings.tmuxPath, forKey: Key.tmuxPath)
        defaults.set(settings.tmuxSocketName, forKey: Key.tmuxSocketName)
        defaults.set(settings.soundEnabled, forKey: Key.soundEnabled)
        defaults.set(settings.startSound, forKey: Key.startSound)
        defaults.set(settings.stopSound, forKey: Key.stopSound)
        defaults.set(settings.soundVolume, forKey: Key.soundVolume)
        defaults.set(settings.minStartStopGap, forKey: Key.minStartStopGap)
        defaults.set(settings.checkPaneState, forKey: Key.checkPaneState)
        defaults.set(settings.holdRepeatInterval, forKey: Key.holdRepeatInterval)
        defaults.set(settings.mouseChordEnabled, forKey: Key.mouseChordEnabled)
    }

    private struct LegacyFile: Decodable {
        var hotkey: String?
        var tmuxTarget: String?
        var tmuxPath: String?
        var tmuxSocketName: String?
        var minHoldSeconds: Double?
    }

    /// Imports the old config.json into UserDefaults the first time only.
    /// Returns a short log message describing what happened, or nil.
    @discardableResult
    static func importLegacyConfigIfNeeded(into defaults: UserDefaults, fileURL: URL = legacyConfigURL) -> String? {
        guard !defaults.bool(forKey: Key.legacyConfigImported) else { return nil }
        defaults.set(true, forKey: Key.legacyConfigImported)

        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let file = try? JSONDecoder().decode(LegacyFile.self, from: data) else {
            return "Old config.json is not valid JSON; ignored"
        }

        var settings = load(from: defaults)
        if let name = file.hotkey, let hotkey = Hotkey.parse(name) {
            settings.hotkey = hotkey
        }
        if let target = file.tmuxTarget, TmuxClient.isValidTarget(target) {
            settings.tmuxTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let path = file.tmuxPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            settings.tmuxPath = path
        }
        if let socket = file.tmuxSocketName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            settings.tmuxSocketName = socket
        }
        if let hold = file.minHoldSeconds {
            settings.minHoldSeconds = AppSettings.clampHold(hold)
        }
        save(settings, to: defaults)
        return "Imported settings from \(fileURL.path)"
    }
}
