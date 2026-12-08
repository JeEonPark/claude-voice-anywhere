import SwiftUI

/// The Settings window. UI text is Korean (this is a personal tool); code
/// comments stay in English.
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

    private var holdText: String { String(format: "%.1f초", model.minHoldSeconds) }

    // MARK: 준비 상태

    private var readinessSection: some View {
        Section {
            summaryBanner

            if model.inputMonitoringRequired {
                CheckRow(
                    state: model.inputMonitoringReady ? .ok : .problem,
                    title: "입력 모니터링 권한",
                    detail: model.inputMonitoringGranted
                        ? "허용되어 있습니다."
                        : (model.inputMonitoringReady
                            ? "손쉬운 사용 권한으로 동작 중입니다."
                            : "다른 앱을 쓰는 중에도 단축키를 감지하려면 필요합니다. 시스템 설정에서 Claude Voice Anywhere를 켜세요.")
                ) {
                    Button("시스템 설정 열기", action: model.openInputMonitoringSettings)
                }
            } else {
                CheckRow(
                    state: model.inputMonitoringGranted ? .ok : .notNeeded,
                    title: "입력 모니터링 권한",
                    detail: "현재 단축키(\(model.hotkey.displayName))에는 필요 없습니다."
                ) {
                    Button("시스템 설정 열기", action: model.openInputMonitoringSettings)
                }
            }

            CheckRow(
                state: model.accessibilityGranted ? .ok : (model.accessibilityRequired ? .problem : .notNeeded),
                title: "손쉬운 사용 권한",
                detail: model.accessibilityGranted
                    ? "허용되어 있습니다."
                    : (model.accessibilityRequired
                        ? "F키·かな/英数 단축키를 쓰려면 필요합니다. 시스템 설정에서 Claude Voice Anywhere를 켜세요."
                        : "modifier 키 단축키에는 필요 없습니다.")
            ) {
                Button("시스템 설정 열기", action: model.openAccessibilitySettings)
            }

            CheckRow(
                state: model.isTargetRunning ? .ok : .problem,
                title: "tmux 세션 실행 중",
                detail: sessionDetail
            ) {
                Button("다시 확인") { model.refreshSessions() }
                    .disabled(model.isRefreshingSessions)
            }

            CheckRow(
                state: model.voiceMode == .tap ? .ok : .problem,
                title: "Claude Code 음성 모드 = tap",
                detail: model.voiceMode == .tap
                    ? model.voiceModeDetail
                    : "\(model.voiceModeDetail) Claude Code에서 `/voice tap` 을 입력하세요."
            ) {
                if model.voiceMode != .tap {
                    Button(model.voiceCommandCopied ? "복사됨 ✓" : "/voice tap 복사") { model.copyVoiceCommand() }
                }
                Button("다시 확인") { model.refreshVoiceMode() }
            }
        } header: {
            Text("준비 상태")
        } footer: {
            Text("권한은 이 빌드에 묶여 있어서, 앱을 새로 빌드하면 시스템 설정 목록에서 앱을 지우고(–) 다시 켜야 합니다. 음성 모드는 ~/.claude/settings.json을 읽기만 해서 확인합니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var summaryBanner: some View {
        let problems = model.readinessProblems
        return HStack(spacing: 10) {
            Image(systemName: problems == 0 ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(problems == 0 ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(problems == 0 ? "준비 완료" : "확인할 항목이 \(problems)개 있습니다")
                    .font(.headline)
                Text(
                    problems == 0
                        ? "\(model.hotkey.displayName) 키를 누른 채로 말하고, 떼면 전송됩니다."
                        : "아래에서 ! 표시된 항목을 해결하세요."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var sessionDetail: String {
        if !model.isTargetValid { return "전송 대상 세션 이름을 입력하세요." }
        if !model.sessionsLoaded { return "tmux를 확인하는 중…" }
        if model.isTargetRunning { return "\(model.targetSessionName) 세션이 실행 중입니다." }
        if let error = model.sessionsError { return "\(model.targetSessionName) 세션이 없습니다. \(error)" }
        return "\(model.targetSessionName) 세션이 없습니다. 이 상태로 단축키를 누르면 알림만 뜨고 아무것도 보내지 않습니다."
    }

    // MARK: 사용 방법

    private var howToSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                StepRow(number: 1, text: "비서 세션(\(model.targetSessionName))의 입력창이 비어 있는지 확인합니다.")
                StepRow(
                    number: 2,
                    text: "\(model.hotkey.displayName) 키를 누르고 있는 동안 말합니다." + (model.soundEnabled ? " (시작할 때 소리)" : ""))
                StepRow(number: 3, text: "키에서 손을 떼면 받아쓴 내용이 전송됩니다." + (model.soundEnabled ? " (끝날 때 소리)" : ""))
                StepRow(
                    number: 4,
                    text: model.minHoldSeconds <= 0
                        ? "최소 누름 시간이 0초라서 누르는 즉시 녹음이 시작됩니다."
                        : "\(holdText)보다 짧게 누르거나 다른 키와 함께 누르면 아무것도 보내지 않습니다.")
            }
            .padding(.vertical, 2)
        } header: {
            Text("사용 방법")
        }
    }

    // MARK: 단축키

    private var hotkeySection: some View {
        Section {
            LabeledContent {
                HotkeyRecorder(model: model)
            } label: {
                ItemLabel(title: "단축키", help: "클릭한 뒤 쓸 키를 누르세요. 오른쪽 ⌥처럼 modifier 키 하나만 눌러도 됩니다.")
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
                    Text(String(format: "%.1f s", model.minHoldSeconds))
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
            } label: {
                ItemLabel(
                    title: "최소 누름 시간",
                    help: model.minHoldSeconds <= 0
                        ? "0초: 누르는 즉시 시작합니다."
                        : "이보다 짧게 누르면 무시합니다. 실수로 살짝 눌러도 녹음되지 않습니다.")
            }
        } header: {
            Text("단축키")
        }
    }

    // MARK: 전송 대상

    private var targetSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Picker("", selection: $model.tmuxTarget) {
                        ForEach(model.sessionChoices, id: \.self) { name in
                            Text(model.sessions.contains(name) ? name : "\(name) (실행 중 아님)").tag(name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    Button {
                        model.refreshSessions()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("tmux list-sessions로 목록을 다시 불러옵니다")
                    .disabled(model.isRefreshingSessions)
                }
            } label: {
                ItemLabel(title: "tmux 세션", help: "실행 중인 세션 목록에서 고릅니다.")
            }
            LabeledContent {
                TextField("", text: $model.tmuxTarget, prompt: Text("세션 이름 또는 세션:창.pane"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .multilineTextAlignment(.leading)
            } label: {
                ItemLabel(title: "직접 입력", help: "목록에 없으면 이름을 직접 적습니다. 이름이 정확히 같은 세션에만 보냅니다.")
            }
        } header: {
            Text("전송 대상")
        }
    }

    // MARK: 효과음

    private var soundSection: some View {
        Section {
            Toggle(isOn: $model.soundEnabled) {
                ItemLabel(title: "효과음 사용", help: "녹음이 시작되고 끝날 때 짧은 소리를 냅니다. 아무것도 보내지 않은 누름에는 소리가 나지 않습니다.")
            }
            soundPicker(title: "시작음", selection: $model.startSound)
            soundPicker(title: "종료음", selection: $model.stopSound)
            LabeledContent {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $model.soundVolume, in: 0...1)
                        .frame(width: 160)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            } label: {
                ItemLabel(title: "음량", help: "시스템 음량 안에서의 상대 크기입니다.")
            }
            .disabled(!model.soundEnabled)
        } header: {
            Text("효과음")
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
                .help("미리 듣기")
            }
        }
        .disabled(!model.soundEnabled)
    }

    // MARK: 고급

    private var advancedSection: some View {
        Section {
            DisclosureGroup("고급", isExpanded: $showAdvanced) {
                LabeledContent {
                    TextField("", text: $model.tmuxPath, prompt: Text("/opt/homebrew/bin/tmux"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .multilineTextAlignment(.leading)
                } label: {
                    ItemLabel(title: "tmux 경로", help: "보통은 바꿀 필요가 없습니다.")
                }
                LabeledContent {
                    TextField("", text: $model.tmuxSocketName, prompt: Text("기본 서버"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .multilineTextAlignment(.leading)
                } label: {
                    ItemLabel(title: "tmux 소켓 (-L)", help: "별도 tmux 서버를 쓸 때만 적습니다.")
                }
                CheckRow(
                    state: (model.notificationsAllowed ?? false) ? .ok : .notNeeded,
                    title: "알림 (선택)",
                    detail: (model.notificationsAllowed ?? false)
                        ? "세션이 없을 때 알림을 띄웁니다."
                        : "꺼져 있으면 메뉴바 아이콘만 잠깐 경고로 바뀝니다."
                ) {
                    Button("시스템 설정 열기", action: model.openNotificationSettings)
                }
                HStack {
                    Spacer()
                    Button("기본값으로 되돌리기") { model.resetToDefaults() }
                }
            }
        } footer: {
            Text("바꾼 내용은 바로 적용되고 자동으로 저장됩니다.")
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
                    Text(model.isCapturingHotkey ? "키를 누르세요…" : model.hotkey.displayName)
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
            .help("클릭한 뒤 쓸 키를 누르세요 (Esc로 취소)")

            if model.isCapturingHotkey {
                Button("취소") { model.cancelHotkeyCapture() }
            }
        }
    }
}
