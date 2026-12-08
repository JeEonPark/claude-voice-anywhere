import Foundation

/// Claude Code's voice dictation mode as configured in its user settings.
enum ClaudeVoiceMode: Equatable {
    case tap
    /// Voice is set to another mode, e.g. "hold".
    case otherMode(String)
    case disabled
    /// No settings file, or no voice mode in it.
    case notConfigured
    case unreadable
}

/// Reads ~/.claude/settings.json strictly read-only and looks only at the
/// voice keys (`voice.enabled`, `voice.mode`, and the older top-level
/// `voiceEnabled`). The file is never written and nothing else is used.
enum ClaudeVoiceSettings {
    static var userSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json", isDirectory: false)
    }

    static func read(from url: URL = userSettingsURL) -> ClaudeVoiceMode {
        guard FileManager.default.fileExists(atPath: url.path) else { return .notConfigured }
        guard let data = try? Data(contentsOf: url),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return .unreadable }

        let voice = root["voice"] as? [String: Any]
        let enabled = (voice?["enabled"] as? Bool) ?? (root["voiceEnabled"] as? Bool)
        if enabled == false { return .disabled }
        guard let mode = voice?["mode"] as? String else { return .notConfigured }
        return mode.lowercased() == "tap" ? .tap : .otherMode(mode)
    }
}
