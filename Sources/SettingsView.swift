import SwiftUI

/// The Settings window: a readiness checklist, a short how-to, then grouped
/// settings with help text under each item.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var showAdvanced = false

    var body: some View {
        Form {
            readinessSection
            howToSection
            hotkeySection
            targetSection
            soundSection
            advancedSection
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 820)
    }

    private var holdText: String { String(format: "%.1f s", model.minHoldSeconds) }

    // MARK: Readiness

    private var readinessSection: some View {
        Section {
            summaryBanner

            if model.inputMonitoringRequired {
                CheckRow(
                    state: model.inputMonitoringReady ? .ok : .problem,
                    title: "Input Monitoring permission",
                    detail: model.inputMonitoringGranted
                        ? "Granted."
                        : (model.inputMonitoringReady
                            ? "Working through the Accessibility permission."
                            : "Needed to see the hotkey while other apps are in front. Turn on Claude Voice Anywhere in System Settings.")
                ) {
                    Button("Open System Settings", action: model.openInputMonitoringSettings)
                }
            } else {
                CheckRow(
                    state: model.inputMonitoringGranted ? .ok : .notNeeded,
                    title: "Input Monitoring permission",
                    detail: "Not needed with Accessibility granted."
                ) {
                    Button("Open System Settings", action: model.openInputMonitoringSettings)
                }
            }

            CheckRow(
                state: model.accessibilityGranted ? .ok : (model.accessibilityRequired ? .problem : .notNeeded),
                title: "Accessibility permission",
                detail: model.accessibilityGranted
                    ? "Granted."
                    : (model.accessibilityRequired
                        ? "Needed for F-key and かな/英数 hotkeys and for the mouse side buttons. Turn on Claude Voice Anywhere in System Settings."
                        : "Not needed for modifier hotkeys.")
            ) {
                Button("Open System Settings", action: model.openAccessibilitySettings)
            }

            CheckRow(
                state: model.isTargetRunning ? .ok : .problem,
                title: "tmux session running",
                detail: sessionDetail
            ) {
                Button("Check Again") { model.refreshSessions() }
                    .disabled(model.isRefreshingSessions)
            }

            CheckRow(
                state: model.voiceConfig.mode.isUsable ? .ok : .problem,
                title: "Claude Code voice mode: \(model.voiceModeName)",
                detail: model.voiceModeDetail
            ) {
                if !model.voiceConfig.mode.isUsable {
                    copyButton("/voice tap")
                    copyButton("/voice hold")
                }
                Button("Check Again") { model.refreshVoiceMode() }
            }
        } header: {
            Text("Readiness")
        } footer: {
            Text("Permissions belong to this exact build: after a rebuild, remove the app from the list in System Settings (–) and turn it on again. The voice mode is read from ~/.claude/settings.json without changing it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func copyButton(_ command: String) -> some View {
        Button(model.copiedCommand == command ? "Copied ✓" : "Copy \(command)") { model.copyCommand(command) }
    }

    private var summaryBanner: some View {
        let problems = model.readinessProblems
        return HStack(spacing: 10) {
            Image(systemName: problems == 0 ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(problems == 0 ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(problems == 0 ? "Ready" : (problems == 1 ? "1 item needs attention" : "\(problems) items need attention"))
                    .font(.headline)
                Text(
                    problems == 0
                        ? "Hold \(model.settings.triggerName), speak, and release to send."
                        : "Fix the items marked ! below."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var sessionDetail: String {
        if !model.isTargetValid { return "Enter the target session name." }
        if !model.sessionsLoaded { return "Checking tmux…" }
        if model.isTargetRunning { return "\(model.targetSessionName) is running." }
        if let error = model.sessionsError { return "\(model.targetSessionName) is not running. \(error)" }
        return "\(model.targetSessionName) is not running. The hotkey will only show a notification and send nothing."
    }

    // MARK: How to use

    private var howToSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                switch model.voiceConfig.mode {
                case .hold:
                    StepRow(
                        number: 1,
                        text: "Hold \(model.settings.triggerName) and speak." + (model.soundEnabled ? " (start sound)" : ""))
                    StepRow(
                        number: 2,
                        text: "Release. Claude Code transcribes what you said into its prompt."
                            + (model.soundEnabled ? " (stop sound)" : ""))
                    StepRow(
                        number: 3,
                        text: model.voiceConfig.autoSubmit
                            ? "Claude Code sends it by itself (auto-submit is on)."
                            : "The app presses Enter once the transcript is in the prompt.")
                default:
                    StepRow(number: 1, text: "Make sure the prompt in \(model.targetSessionName) is empty.")
                    StepRow(
                        number: 2,
                        text: "Hold \(model.settings.triggerName) and speak." + (model.soundEnabled ? " (start sound)" : ""))
                    StepRow(number: 3, text: "Release to send what you said." + (model.soundEnabled ? " (stop sound)" : ""))
                }
                StepRow(
                    number: 4,
                    text: model.minHoldSeconds <= 0
                        ? "The minimum hold is 0 s, so every press starts right away."
                        : "Presses shorter than \(holdText), or together with other keys, send nothing.")
            }
            .padding(.vertical, 2)
        } header: {
            Text("How to use")
        } footer: {
            Text("The app follows Claude Code's voice mode (currently \(model.voiceModeName)). Switch it in Claude Code with `/voice tap` or `/voice hold`; the app picks it up automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Hotkey

    private var hotkeySection: some View {
        Section {
            LabeledContent {
                Text(model.voiceModeName)
                    .foregroundStyle(model.voiceConfig.mode.isUsable ? Color.primary : Color.orange)
            } label: {
                ItemLabel(title: "Mode", help: "Follows Claude Code's voice mode (/voice tap or /voice hold). Not set here.")
            }
            LabeledContent {
                HotkeyRecorder(model: model)
            } label: {
                ItemLabel(title: "Hotkey", help: "Click, then press the key to use. A single modifier such as right ⌥ works.")
            }
            Toggle(isOn: $model.mouseChordEnabled) {
                ItemLabel(
                    title: "Mouse side buttons",
                    help: "Hold both side (thumb) buttons together to talk; release either one to stop. One button alone still does back / forward.")
            }
            if let hint = model.captureHint {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            LabeledContent {
                HStack(spacing: 10) {
                    Slider(value: $model.minHoldSeconds, in: AppSettings.minHoldRange, step: 0.1)
                        .frame(width: 180)
                    Text(holdText)
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
            } label: {
                ItemLabel(
                    title: "Minimum hold",
                    help: model.minHoldSeconds <= 0
                        ? "0 s: every press starts right away."
                        : "Shorter presses are ignored, so a stray tap never starts a recording.")
            }
        } header: {
            Text("Hotkey")
        }
    }

    // MARK: Target

    private var targetSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Picker("", selection: $model.tmuxTarget) {
                        ForEach(model.sessionChoices, id: \.self) { name in
                            Text(model.sessions.contains(name) ? name : "\(name) (not running)").tag(name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    Button {
                        model.refreshSessions()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Reload the list from tmux list-sessions")
                    .disabled(model.isRefreshingSessions)
                }
            } label: {
                ItemLabel(title: "tmux session", help: "Pick from the running sessions.")
            }
            LabeledContent {
                TextField("", text: $model.tmuxTarget, prompt: Text("session or session:window.pane"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .multilineTextAlignment(.leading)
            } label: {
                ItemLabel(title: "Custom target", help: "Type a name if it is not in the list. Only an exact session name matches.")
            }
        } header: {
            Text("Target")
        }
    }

    // MARK: Sounds

    private var soundSection: some View {
        Section {
            Toggle(isOn: $model.soundEnabled) {
                ItemLabel(title: "Play sounds", help: "A short sound when recording starts and stops. Presses that send nothing stay silent.")
            }
            soundPicker(title: "Start sound", selection: $model.startSound)
            soundPicker(title: "Stop sound", selection: $model.stopSound)
            LabeledContent {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $model.soundVolume, in: 0...1)
                        .frame(width: 160)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            } label: {
                ItemLabel(title: "Volume", help: "Relative to the system volume.")
            }
            .disabled(!model.soundEnabled)
        } header: {
            Text("Sounds")
        }
    }

    private func soundPicker(title: String, selection: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Picker("", selection: selection) {
                    ForEach(model.soundOptions) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
                Button {
                    model.previewSound(selection.wrappedValue)
                } label: {
                    Image(systemName: "play.fill")
                }
                .help("Preview")
            }
        }
        .disabled(!model.soundEnabled)
    }

    // MARK: Advanced

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                Toggle(isOn: $model.checkPaneState) {
                    ItemLabel(
                        title: "Check Claude Code's screen",
                        help: "Reads the target pane (read-only) to see whether Claude Code is recording or still transcribing, so a quick tap cannot leave a recording running. Turn off only if it misbehaves.")
                }
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $model.minStartStopGap, in: AppSettings.minStartStopGapRange, step: 0.1)
                            .frame(width: 160)
                        Text(String(format: "%.1f s", model.minStartStopGap))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                } label: {
                    ItemLabel(
                        title: "Tap mode: minimum start-to-stop time",
                        help: "After a quick tap, the stop Space waits until this long after the start Space.")
                }
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $model.holdRepeatInterval, in: AppSettings.holdRepeatIntervalRange, step: 0.01)
                            .frame(width: 160)
                        Text(String(format: "%.0f ms", model.holdRepeatInterval * 1000))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                } label: {
                    ItemLabel(
                        title: "Hold mode: Space repeat interval",
                        help: "How often Space is sent while the key is held, like key auto-repeat. Claude Code stops 200 ms after the last one.")
                }
                LabeledContent {
                    TextField("", text: $model.tmuxPath, prompt: Text("/opt/homebrew/bin/tmux"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .multilineTextAlignment(.leading)
                } label: {
                    ItemLabel(title: "tmux path", help: "Usually no need to change this.")
                }
                LabeledContent {
                    TextField("", text: $model.tmuxSocketName, prompt: Text("default server"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .multilineTextAlignment(.leading)
                } label: {
                    ItemLabel(title: "tmux socket (-L)", help: "Only for a separate tmux server.")
                }
                CheckRow(
                    state: (model.notificationsAllowed ?? false) ? .ok : .notNeeded,
                    title: "Notifications (optional)",
                    detail: (model.notificationsAllowed ?? false)
                        ? "A banner appears when the tmux session is missing."
                        : "When off, only the menu-bar icon flashes a warning."
                ) {
                    Button("Open System Settings", action: model.openNotificationSettings)
                }
                HStack {
                    Spacer()
                    Button("Restore Defaults") { model.resetToDefaults() }
                }
            }
        } footer: {
            Text("Changes apply immediately and are saved automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Building blocks

/// Title with a short help line underneath.
private struct ItemLabel: View {
    let title: String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(help)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct StepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private enum CheckState {
    case ok, problem, notNeeded
}

/// One checklist line: ✓ / ! / – icon, title, explanation, fix buttons.
private struct CheckRow<Actions: View>: View {
    let state: CheckState
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
                .font(.title3)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                // Markdown so `/voice tap` renders as code.
                Text((try? AttributedString(markdown: detail)) ?? AttributedString(detail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) { actions() }
                .controlSize(.small)
        }
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        case .problem:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
        case .notNeeded:
            Image(systemName: "minus.circle").foregroundStyle(Color.secondary)
        }
    }
}

/// Click to record a new hotkey, then press the key (a single modifier such as
/// right ⌥ works too). Esc or Cancel stops recording.
private struct HotkeyRecorder: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if model.isCapturingHotkey {
                    model.cancelHotkeyCapture()
                } else {
                    model.beginHotkeyCapture()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.isCapturingHotkey ? "record.circle" : "keyboard")
                        .foregroundStyle(model.isCapturingHotkey ? Color.red : Color.secondary)
                    Text(model.isCapturingHotkey ? "Press a key…" : model.hotkey.displayName)
                        .fontWeight(.medium)
                }
                .frame(minWidth: 170)
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(model.isCapturingHotkey ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(model.isCapturingHotkey ? Color.accentColor : Color(nsColor: .separatorColor))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click, then press the key to use (Esc cancels)")

            if model.isCapturingHotkey {
                Button("Cancel") { model.cancelHotkeyCapture() }
            }
        }
    }
}
