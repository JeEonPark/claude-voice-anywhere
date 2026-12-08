import Foundation

/// Claude Code's voice dictation mode as configured in its user settings.
/// The app follows it: tap mode gets a start/stop Space pair, hold mode gets
/// repeated Spaces while the hotkey is held.
enum ClaudeVoiceMode: Equatable {
    case tap
    case hold
    /// Voice dictation is turned off (or was never turned on).
    case disabled
    /// Voice is on but set to a mode this app does not know.
    case otherMode(String)
    case unreadable

    var isUsable: Bool { self == .tap || self == .hold }
}

struct ClaudeVoiceConfig: Equatable {
    var mode: ClaudeVoiceMode
    /// `voice.autoSubmit`: Claude Code submits the transcript by itself.
    var autoSubmit: Bool
}

/// Reads ~/.claude/settings.json strictly read-only and looks only at the
/// voice keys (`voice.enabled`, `voice.mode`, `voice.autoSubmit`, and the older
/// top-level `voiceEnabled`). The file is never written and nothing else in it
/// is used.
enum ClaudeVoiceSettings {
    static var userSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json", isDirectory: false)
    }

    static func read(from url: URL = userSettingsURL) -> ClaudeVoiceConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ClaudeVoiceConfig(mode: .disabled, autoSubmit: false)
        }
        guard let data = try? Data(contentsOf: url),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return ClaudeVoiceConfig(mode: .unreadable, autoSubmit: false) }

        let voice = root["voice"] as? [String: Any]
        let autoSubmit = voice?["autoSubmit"] as? Bool ?? false
        let enabled = (voice?["enabled"] as? Bool) ?? (root["voiceEnabled"] as? Bool)
        guard enabled == true else { return ClaudeVoiceConfig(mode: .disabled, autoSubmit: autoSubmit) }

        // Claude Code itself defaults to hold when no mode is set.
        let mode = (voice?["mode"] as? String ?? "hold").lowercased()
        switch mode {
        case "tap": return ClaudeVoiceConfig(mode: .tap, autoSubmit: autoSubmit)
        case "hold": return ClaudeVoiceConfig(mode: .hold, autoSubmit: autoSubmit)
        default: return ClaudeVoiceConfig(mode: .otherMode(mode), autoSubmit: autoSubmit)
        }
    }
}
