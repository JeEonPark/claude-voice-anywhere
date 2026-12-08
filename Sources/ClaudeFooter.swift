import Foundation

/// Claude Code's dictation state as shown on screen.
enum PaneVoiceState: Equatable {
    case idle
    /// Hold mode warm-up ("keep holding…") before recording starts.
    case warmingUp
    case recording
    case processing
    /// The pane could not be read (tmux error, no target, ...).
    case unavailable(String)
}

/// What the app reads from Claude Code's pane.
struct PaneSnapshot: Equatable {
    var state: PaneVoiceState
    /// Text in the prompt box, or nil if no prompt box is visible.
    var prompt: String?
    /// The footer lines as shown, to notice any change after a Space.
    var footer: String = ""
}

/// Reads Claude Code's voice indicator and prompt from a captured pane
/// (`tmux capture-pane -p`). The strings come from Claude Code 2.1.333:
///
///   recording, tap mode:  "● REC · tap to send"
///   recording, hold mode: "listening…"
///   hold warm-up:         "keep holding…"
///   processing:           "Transcribing…"
///   idle:                 no indicator
///
/// The screen ends with: output, a rule, the "❯" prompt (one or more lines),
/// a rule, then the footer. Only the footer is searched for the indicator, so
/// conversation text above can never be mistaken for it.
enum ClaudeFooter {
    static func snapshot(fromPane text: String) -> PaneSnapshot {
        let lines = text.components(separatedBy: "\n")
        let ruleIndices = lines.indices.filter { isRule(lines[$0]) }

        let footer: [String]
        if let last = ruleIndices.last {
            footer = Array(lines[(last + 1)...])
        } else {
            // No prompt box visible (e.g. a dialog): fall back to the last lines.
            footer = Array(lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(3))
        }

        var prompt: String?
        if ruleIndices.count >= 2 {
            let top = ruleIndices[ruleIndices.count - 2]
            let bottom = ruleIndices[ruleIndices.count - 1]
            prompt = promptText(Array(lines[(top + 1)..<bottom]))
        }
        let footerText = footer.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return PaneSnapshot(state: state(ofFooter: footer), prompt: prompt, footer: footerText)
    }

    static func voiceState(fromPane text: String) -> PaneVoiceState {
        snapshot(fromPane: text).state
    }

    private static func state(ofFooter footer: [String]) -> PaneVoiceState {
        for line in footer {
            if line.contains("Transcribing…") || line.contains("Transcribing...") { return .processing }
            if line.contains("keep holding…") { return .warmingUp }
            if line.contains("tap to send") || line.contains("listening…")
                || line.range(of: #"\bREC\b"#, options: .regularExpression) != nil
            {
                return .recording
            }
        }
        return .idle
    }

    /// The prompt box lines with the "❯" marker removed, joined and trimmed.
    private static func promptText(_ lines: [String]) -> String? {
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces),
            first.hasPrefix("❯") || first.hasPrefix(">")
        else { return nil }
        var parts = [String(first.dropFirst())]
        parts += lines.dropFirst().map { $0 }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A horizontal rule like the ones Claude Code draws around the prompt.
    static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 10 else { return false }
        return trimmed.allSatisfy { $0 == "─" || $0 == "━" || $0 == "═" }
    }
}
