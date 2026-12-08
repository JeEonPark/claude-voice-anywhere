import CoreGraphics
import Foundation

/// A push-to-talk key. Either a modifier key used on its own (detected via
/// flagsChanged events) or a regular key (detected via keyDown/keyUp).
struct Hotkey: Equatable {
    enum Kind: Equatable {
        /// `deviceMask` is the device-dependent bit that tells left and right
        /// variants apart; `genericFlag` is the device-independent flag.
        case modifier(deviceMask: UInt64, genericFlag: CGEventFlags)
        case key
    }

    let keyCode: CGKeyCode
    let kind: Kind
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

    static let rightOption = Hotkey(
        keyCode: 61,
        kind: .modifier(deviceMask: deviceRightOption, genericFlag: .maskAlternate),
        displayName: "Right Option")

    private static let modifiers: [String: Hotkey] = [
        "rightoption": rightOption,
        "leftoption": Hotkey(
            keyCode: 58, kind: .modifier(deviceMask: deviceLeftOption, genericFlag: .maskAlternate),
            displayName: "Left Option"),
        "rightcommand": Hotkey(
            keyCode: 54, kind: .modifier(deviceMask: deviceRightCommand, genericFlag: .maskCommand),
            displayName: "Right Command"),
        "leftcommand": Hotkey(
            keyCode: 55, kind: .modifier(deviceMask: deviceLeftCommand, genericFlag: .maskCommand),
            displayName: "Left Command"),
        "rightcontrol": Hotkey(
            keyCode: 62, kind: .modifier(deviceMask: deviceRightControl, genericFlag: .maskControl),
            displayName: "Right Control"),
        "leftcontrol": Hotkey(
            keyCode: 59, kind: .modifier(deviceMask: deviceLeftControl, genericFlag: .maskControl),
            displayName: "Left Control"),
        "rightshift": Hotkey(
            keyCode: 60, kind: .modifier(deviceMask: deviceRightShift, genericFlag: .maskShift),
            displayName: "Right Shift"),
        "leftshift": Hotkey(
            keyCode: 56, kind: .modifier(deviceMask: deviceLeftShift, genericFlag: .maskShift),
            displayName: "Left Shift"),
        "fn": Hotkey(
            keyCode: 63,
            kind: .modifier(
                deviceMask: CGEventFlags.maskSecondaryFn.rawValue, genericFlag: .maskSecondaryFn),
            displayName: "Fn"),
    ]

    private static let aliases: [String: String] = [
        "rightalt": "rightoption", "rightopt": "rightoption",
        "leftalt": "leftoption", "leftopt": "leftoption",
        "rightcmd": "rightcommand", "leftcmd": "leftcommand",
        "rightctrl": "rightcontrol", "leftctrl": "leftcontrol",
        "function": "fn", "globe": "fn",
    ]

    // Regular keys that are handy as dedicated push-to-talk keys.
    private static let keys: [String: (CGKeyCode, String)] = [
        "f13": (105, "F13"), "f14": (107, "F14"), "f15": (113, "F15"), "f16": (106, "F16"),
        "f17": (64, "F17"), "f18": (79, "F18"), "f19": (80, "F19"), "f20": (90, "F20"),
        "jiskana": (104, "かな (JIS Kana)"), "jiseisu": (102, "英数 (JIS Eisu)"),
    ]

    /// Parses names such as "rightOption", "right_option", "F13" or "keyCode:105".
    static func parse(_ raw: String) -> Hotkey? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("keycode:") {
            let number = lower.dropFirst("keycode:".count).trimmingCharacters(in: .whitespaces)
            guard let code = UInt16(number), code < 128 else { return nil }
            // A raw key code that is actually a modifier maps to its named entry.
            if let named = modifiers.values.first(where: { $0.keyCode == code }) {
                return named
            }
            return Hotkey(keyCode: code, kind: .key, displayName: "Key code \(code)")
        }
        var key = lower.filter { $0.isLetter || $0.isNumber }
        key = aliases[key] ?? key
        if let modifier = modifiers[key] { return modifier }
        if let entry = keys[key] { return Hotkey(keyCode: entry.0, kind: .key, displayName: entry.1) }
        return nil
    }
}

struct AppConfig {
    var hotkeyName: String
    var hotkey: Hotkey
    var tmuxTarget: String
    var tmuxPath: String
    var tmuxSocketName: String
    var minHoldSeconds: Double

    static let defaultHotkeyName = "rightOption"
    static let defaultTmuxTarget = "mykanban-secretary"
    static let defaultTmuxPath = "/opt/homebrew/bin/tmux"
    static let defaultMinHoldSeconds = 0.3

    static let defaults = AppConfig(
        hotkeyName: defaultHotkeyName,
        hotkey: .rightOption,
        tmuxTarget: defaultTmuxTarget,
        tmuxPath: defaultTmuxPath,
        tmuxSocketName: "",
        minHoldSeconds: defaultMinHoldSeconds)
}

/// Reads and creates the JSON config file at
/// ~/.config/claude-voice-anywhere/config.json.
enum ConfigStore {
    /// Shape of the file on disk. Every key is optional; missing keys use defaults.
    private struct FileContents: Decodable {
        var hotkey: String?
        var tmuxTarget: String?
        var tmuxPath: String?
        var tmuxSocketName: String?
        var minHoldSeconds: Double?
    }

    static var directoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("claude-voice-anywhere", isDirectory: true)
    }

    static var fileURL: URL {
        directoryURL.appendingPathComponent("config.json", isDirectory: false)
    }

    static let defaultFileContents = """
        {
          "hotkey": "\(AppConfig.defaultHotkeyName)",
          "tmuxTarget": "\(AppConfig.defaultTmuxTarget)",
          "tmuxPath": "\(AppConfig.defaultTmuxPath)",
          "tmuxSocketName": "",
          "minHoldSeconds": \(AppConfig.defaultMinHoldSeconds)
        }

        """

    /// Writes the default config if no file exists yet.
    static func ensureFileExists() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) { return }
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try defaultFileContents.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// Loads the config. Invalid values fall back to defaults and are reported
    /// as human-readable warnings instead of failing.
    static func load() -> (config: AppConfig, warnings: [String]) {
        var warnings: [String] = []
        var config = AppConfig.defaults

        do {
            try ensureFileExists()
        } catch {
            warnings.append("Could not create config file: \(error.localizedDescription)")
            return (config, warnings)
        }

        let contents: FileContents
        do {
            let data = try Data(contentsOf: fileURL)
            contents = try JSONDecoder().decode(FileContents.self, from: data)
        } catch {
            warnings.append("config.json is not valid JSON; using defaults")
            return (config, warnings)
        }

        if let name = contents.hotkey {
            if let hotkey = Hotkey.parse(name) {
                config.hotkeyName = name
                config.hotkey = hotkey
            } else {
                warnings.append("Unknown hotkey \"\(name)\"; using \(AppConfig.defaultHotkeyName)")
            }
        }

        if let target = contents.tmuxTarget?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if target.isEmpty || target.hasPrefix("-") {
                warnings.append("Invalid tmuxTarget; using \(AppConfig.defaultTmuxTarget)")
            } else {
                config.tmuxTarget = target
            }
        }

        if let path = contents.tmuxPath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !path.isEmpty
        {
            config.tmuxPath = path
        }
        if !FileManager.default.isExecutableFile(atPath: config.tmuxPath) {
            warnings.append("tmux not found at \(config.tmuxPath)")
        }

        if let socket = contents.tmuxSocketName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if socket.hasPrefix("-") || socket.contains("/") {
                warnings.append("Invalid tmuxSocketName; using the default tmux server")
            } else {
                config.tmuxSocketName = socket
            }
        }

        if let hold = contents.minHoldSeconds {
            let clamped = min(max(hold, 0.05), 5.0)
            if clamped != hold {
                warnings.append("minHoldSeconds must be between 0.05 and 5; using \(clamped)")
            }
            config.minHoldSeconds = clamped
        }

        return (config, warnings)
    }
}
