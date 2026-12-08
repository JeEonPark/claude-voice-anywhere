import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var showAdvanced = false

    var body: some View {
        Form {
            hotkeySection
            sessionSection
            permissionSection
            advancedSection
        }
        .formStyle(.grouped)
        .frame(width: 540)
    }

    // MARK: Push-to-talk

    private var hotkeySection: some View {
        Section {
            LabeledContent("Hotkey") {
                HotkeyRecorder(model: model)
            }
            if let hint = model.captureHint {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            LabeledContent("Minimum hold") {
                HStack(spacing: 10) {
                    Slider(value: $model.minHoldSeconds, in: AppSettings.minHoldRange, step: 0.05)
                        .frame(width: 200)
                    Text(String(format: "%.2f s", model.minHoldSeconds))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            }
        } header: {
            Text("Push-to-talk")
        } footer: {
            Text("Hold the hotkey to start dictation and release it to send. Presses shorter than the minimum hold send nothing.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: tmux session

    private var sessionSection: some View {
        Section {
            HStack(spacing: 8) {
                Picker("tmux session", selection: $model.tmuxTarget) {
                    ForEach(model.sessionChoices, id: \.self) { name in
                        Text(model.sessions.contains(name) ? name : "\(name) (not running)").tag(name)
                    }
                }
                Button {
                    model.refreshSessions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload the list from tmux list-sessions")
                .disabled(model.isRefreshingSessions)
            }
            LabeledContent("Target") {
                TextField("", text: $model.tmuxTarget, prompt: Text("session or session:window.pane"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                    .multilineTextAlignment(.leading)
            }
            targetStatus
        } header: {
            Text("Claude Code session")
        } footer: {
            Text("The Space keys go to this tmux target. Only an exact session name matches.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var targetStatus: some View {
        if !model.isTargetValid {
            StatusLabel(text: "Enter a tmux session name.", systemImage: "exclamationmark.triangle.fill", color: .orange)
        } else if !model.sessionsLoaded {
            StatusLabel(text: "Checking tmux…", systemImage: "clock", color: .secondary)
        } else if model.isTargetRunning {
            StatusLabel(text: "\(model.targetSessionName) is running", systemImage: "checkmark.circle.fill", color: .green)
        } else if let error = model.sessionsError {
            StatusLabel(text: error, systemImage: "exclamationmark.triangle.fill", color: .orange)
        } else {
            StatusLabel(
                text: "\(model.targetSessionName) is not running. The hotkey will only show a notification.",
                systemImage: "exclamationmark.triangle.fill", color: .orange)
        }
    }

    // MARK: Permissions

    private var permissionSection: some View {
        Section {
            PermissionRow(
                title: "Input Monitoring",
                granted: model.inputMonitoringGranted,
                detail: "Lets the app see the hotkey while other apps are in front.",
                open: model.openInputMonitoringSettings)
            PermissionRow(
                title: "Accessibility",
                granted: model.accessibilityGranted,
                detail: model.hotkey.isModifier
                    ? "Not needed for modifier hotkeys."
                    : "Required for F-key and Kana/Eisu hotkeys.",
                open: model.openAccessibilitySettings)
            PermissionRow(
                title: "Notifications",
                granted: model.notificationsAllowed ?? false,
                detail: "Shows a banner when the tmux session is missing.",
                open: model.openNotificationSettings)
            if model.listenerRunning {
                StatusLabel(
                    text: "Listening for \(model.hotkey.displayName)", systemImage: "ear", color: .green)
            } else if model.isCapturingHotkey {
                StatusLabel(text: "Paused while recording a hotkey", systemImage: "pause.circle", color: .secondary)
            } else {
                StatusLabel(
                    text: "Not listening yet. Grant the permission above; the app picks it up automatically.",
                    systemImage: "ear.trianglebadge.exclamationmark", color: .orange)
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text("macOS ties these permissions to this exact build. After a rebuild, remove the app from the list (–) and switch it on again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Advanced

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                LabeledContent("tmux path") {
                    TextField("", text: $model.tmuxPath, prompt: Text("/opt/homebrew/bin/tmux"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                        .multilineTextAlignment(.leading)
                }
                LabeledContent("tmux socket (-L)") {
                    TextField("", text: $model.tmuxSocketName, prompt: Text("default server"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                        .multilineTextAlignment(.leading)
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
            .help("Click, then press the key to use")

            if model.isCapturingHotkey {
                Button("Cancel") { model.cancelHotkeyCapture() }
            }
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let detail: String
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(title): \(granted ? "granted" : "not granted")")
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings…", action: open)
        }
    }
}

private struct StatusLabel: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(color)
        }
        .font(.callout)
    }
}
