// Self-test for the push-to-talk logic and tmux plumbing, without an event tap.
// Drives PushToTalkController with synthetic HotkeyEvents against an isolated
// tmux server (see Tests/run-selftest.sh). Claude Code is played by
// Tests/FakeClaude, which logs every Space it receives and what it did with
// it. Never talks to the default tmux server or a real Claude Code.
//
// Usage: selftest <tmuxPath> <socketName> <rawCaptureFile> <workDir>

import Foundation

let args = CommandLine.arguments
guard args.count == 5 else {
    print("usage: selftest <tmuxPath> <socketName> <rawCaptureFile> <workDir>")
    exit(2)
}
let tmuxPath = args[1]
let socketName = args[2]
let captureURL = URL(fileURLWithPath: args[3])
let workDir = URL(fileURLWithPath: args[4], isDirectory: true)
let rawSession = "cva-raw"

var failures = 0

func check(_ condition: Bool, _ name: String) {
    print("\(condition ? "PASS" : "FAIL")  \(name)")
    if !condition { failures += 1 }
}

func wait(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

func capturedBytes() -> [UInt8] {
    (try? [UInt8](Data(contentsOf: captureURL))) ?? []
}

func client(_ target: String) -> TmuxClient {
    TmuxClient(executablePath: tmuxPath, socketName: socketName, target: target)
}

// MARK: Hotkey parsing

check(Hotkey.parse("rightOption") == .rightOption, "parse rightOption")
check(Hotkey.parse("right_option") == .rightOption, "parse right_option")
check(Hotkey.parse("keyCode:61") == .rightOption, "parse keyCode:61 maps to Right Option")
check(Hotkey.parse("F13")?.keyCode == 105 && Hotkey.parse("F13")?.isModifier == false, "parse F13")
check(Hotkey.parse("leftCmd")?.keyCode == 55, "parse leftCmd alias")
check(Hotkey.parse("bogus") == nil, "reject unknown key name")
check(Hotkey.parse("keyCode:999") == nil, "reject out-of-range key code")
check(Hotkey.from(keyCode: 0) == nil, "reject a text key (A) as hotkey")
check(Hotkey.from(keyCode: 54)?.name == "rightCommand", "key code 54 is Right Command")
check(Hotkey.from(keyCode: 122)?.name == "f1", "key code 122 is F1")

// MARK: Mouse chord (two extra buttons together)

typealias ChordDecision = MouseChord.Decision
let swallow = ChordDecision()
var chord = MouseChord()
check(chord.down(3) == swallow, "chord: the first button is held back")
check(chord.up(3) == ChordDecision(replay: .downAndUp), "chord: a single click is delivered in full")
_ = chord.down(4)
check(chord.windowExpired() == ChordDecision(replay: .down), "chord: a single long press is delivered after the window")
check(chord.up(4) == ChordDecision(pass: true), "chord: its release then passes through")
_ = chord.down(3)
check(chord.down(4) == ChordDecision(change: .began), "chord: two buttons start talking, both swallowed")
check(chord.windowExpired() == swallow, "chord: a late timer does nothing")
check(chord.up(3) == ChordDecision(change: .ended), "chord: releasing either button stops")
check(chord.up(4) == swallow && chord.heldButtons.isEmpty, "chord: the other release is swallowed too")
_ = chord.down(4)
_ = chord.down(3)
check(chord.isActive && chord.up(3).change == .ended && !chord.up(4).pass, "chord: works in the other order")
_ = chord.down(3)
_ = chord.windowExpired()
check(chord.down(4) == ChordDecision(change: .began), "chord: a slow second button still starts talking")
check(chord.up(3) == ChordDecision(pass: true, change: .ended), "chord: a press the app saw gets its release")
check(chord.up(4) == swallow, "chord: the unseen press stays unseen")
check(chord.up(3) == ChordDecision(pass: true), "chord: an unknown release passes through")

// MARK: tmux client

func isExists(_ status: TmuxClient.SessionStatus) -> Bool { if case .exists = status { return true }; return false }
func isMissing(_ status: TmuxClient.SessionStatus) -> Bool { if case .missing = status { return true }; return false }
func isFailed(_ status: TmuxClient.SessionStatus) -> Bool { if case .failed = status { return true }; return false }

let raw = client(rawSession)
let missing = client("cva-no-such-session")
check(isExists(raw.sessionStatus()), "has-session finds test session")
check(isMissing(missing.sessionStatus()), "has-session reports missing session")
check(isMissing(client("cva-ra").sessionStatus()), "a prefix of the session name does not match")
check(isExists(client(rawSession + ":0").sessionStatus()), "session:window target is accepted")
check(isFailed(client("").sessionStatus()), "empty target is refused")
check(isFailed(client("-x").sessionStatus()), "option-like target is refused")
check(!client("").sendSpace().succeeded, "send-keys with empty target is refused")
check(raw.exactPaneTarget == "=\(rawSession):", "session-only pane target is =name:")
check(client("s:1.2").exactPaneTarget == "=s:1.2" && client("s:1.2").exactSessionTarget == "=s", "window/pane target")
check(client("%3").exactPaneTarget == "%3", "pane id is passed through")
let badPath = TmuxClient(executablePath: "/nonexistent/tmux", socketName: socketName, target: rawSession)
check(isFailed(badPath.sessionStatus()), "missing tmux binary is a failure, not a crash")
if case .success(let names) = raw.listSessions() {
    check(Set(names) == ["cva-raw", "cva-tap", "cva-tap-lossy", "cva-hold", "cva-hold-slow"], "list-sessions returns the test sessions")
} else {
    check(false, "list-sessions returns the test sessions")
}
let noServer = TmuxClient(executablePath: tmuxPath, socketName: socketName + "-none", target: rawSession)
if case .success(let names) = noServer.listSessions() {
    check(names.isEmpty, "no tmux server means an empty session list")
} else {
    check(false, "no tmux server means an empty session list")
}

// MARK: Settings storage and one-time import of the old JSON config

let suiteName = socketName  // the script deletes ~/Library/Preferences/<socket>.plist afterwards
let suite = UserDefaults(suiteName: suiteName)!
let legacyURL = workDir.appendingPathComponent("legacy.json")
try! #"{"hotkey": "rightCommand", "tmuxTarget": "my-session", "minHoldSeconds": 0.5}"#
    .write(to: legacyURL, atomically: true, encoding: .utf8)
check(SettingsStorage.load(from: suite) == AppSettings.defaults, "empty defaults load as built-in defaults")
check(SettingsStorage.importLegacyConfigIfNeeded(into: suite, fileURL: legacyURL) != nil, "old config is imported")
var imported = SettingsStorage.load(from: suite)
check(
    imported.hotkey.name == "rightCommand" && imported.tmuxTarget == "my-session" && imported.minHoldSeconds == 0.5,
    "imported values are stored in UserDefaults")
try! #"{"tmuxTarget": "changed-later"}"#.write(to: legacyURL, atomically: true, encoding: .utf8)
check(SettingsStorage.importLegacyConfigIfNeeded(into: suite, fileURL: legacyURL) == nil, "old config is read only once")
check(SettingsStorage.load(from: suite).tmuxTarget == "my-session", "later edits to the old file are ignored")
check(SettingsStorage.load(from: suite).soundEnabled, "sounds are on by default")
check(SettingsStorage.load(from: suite).checkPaneState, "screen check is on by default")
imported.hotkey = Hotkey.parse("f13")!
imported.minHoldSeconds = 0.25
imported.soundEnabled = false
imported.startSound = "system.Tink"
imported.stopSound = "synth.blip"
imported.soundVolume = 0.8
imported.minStartStopGap = 0.7
imported.checkPaneState = false
imported.holdRepeatInterval = 0.05
imported.mouseChordEnabled = false
SettingsStorage.save(imported, to: suite)
check(SettingsStorage.load(from: suite) == imported, "settings round-trip through UserDefaults")
check(AppSettings.clampGap(0) == 0.2, "start-to-stop gap is at least 0.2 s")
check(AppSettings.clampHold(0) == 0, "0 s minimum hold is allowed")
suite.removePersistentDomain(forName: suiteName)

// MARK: Claude Code voice mode (read-only check of a settings.json)

let voiceURL = workDir.appendingPathComponent("claude-settings.json")
func voiceConfig(_ json: String) -> ClaudeVoiceConfig {
    try! json.write(to: voiceURL, atomically: true, encoding: .utf8)
    return ClaudeVoiceSettings.read(from: voiceURL)
}
check(voiceConfig(#"{"voice": {"enabled": true, "mode": "tap"}}"#).mode == .tap, "voice mode tap is detected")
check(voiceConfig(#"{"voice": {"enabled": true, "mode": "hold"}}"#).mode == .hold, "voice mode hold is detected")
check(voiceConfig(#"{"voice": {"enabled": true}}"#).mode == .hold, "no mode means hold (Claude Code's default)")
check(voiceConfig(#"{"voice": {"enabled": true, "mode": "push"}}"#).mode == .otherMode("push"), "unknown mode is reported")
check(voiceConfig(#"{"voice": {"enabled": false, "mode": "tap"}}"#).mode == .disabled, "disabled voice is reported")
check(voiceConfig(#"{"voiceEnabled": false}"#).mode == .disabled, "older voiceEnabled=false is reported")
check(voiceConfig(#"{"theme": "dark"}"#).mode == .disabled, "no voice keys means voice is off")
check(voiceConfig(#"{"voice": {"enabled": true, "mode": "hold", "autoSubmit": true}}"#).autoSubmit, "autoSubmit is read")
check(voiceConfig("not json").mode == .unreadable, "invalid JSON is unreadable")
try? FileManager.default.removeItem(at: voiceURL)
check(ClaudeVoiceSettings.read(from: voiceURL).mode == .disabled, "missing settings file means voice is off")

// MARK: Footer parser (strings from Claude Code 2.1.333)

let rule = String(repeating: "─", count: 40)
func pane(prompt: String = "", footer: String, above: String = "some output") -> String {
    "\(above)\n\n\(rule)\n❯ \(prompt)\n\(rule)\n  \(footer)\n"
}
check(ClaudeFooter.voiceState(fromPane: pane(footer: "⏵⏵ bypass permissions on")) == .idle, "footer: idle")
check(ClaudeFooter.voiceState(fromPane: pane(footer: "● REC · tap to send")) == .recording, "footer: tap recording")
check(ClaudeFooter.voiceState(fromPane: pane(footer: "listening…")) == .recording, "footer: hold recording")
check(ClaudeFooter.voiceState(fromPane: pane(footer: "keep holding…")) == .warmingUp, "footer: hold warm-up")
check(ClaudeFooter.voiceState(fromPane: pane(footer: "Transcribing…")) == .processing, "footer: transcribing")
check(
    ClaudeFooter.voiceState(fromPane: pane(footer: "⏵⏵ bypass permissions on", above: "● REC · tap to send")) == .idle,
    "footer: indicator text in the conversation is ignored")
check(ClaudeFooter.snapshot(fromPane: pane(prompt: "hello there", footer: "")).prompt == "hello there", "prompt text is read")
check(ClaudeFooter.snapshot(fromPane: pane(footer: "")).prompt == "", "empty prompt is read as empty")
check(ClaudeFooter.snapshot(fromPane: "plain shell output\n$ ").prompt == nil, "no prompt box means prompt unknown")
// What the real Claude Code 2.1.333 shows: a session label in the top rule
// and the indicator on the footer's first row.
let labelledRule = String(repeating: "─", count: 40) + " secretary-a4 ─"
func realPane(prompt: String = "", footer: String = "⏵⏵ bypass permissions on") -> String {
    "some output\n\n\(labelledRule)\n❯ \(prompt)\n\(rule)\n\n  \(footer)\n"
}
check(ClaudeFooter.isRule(labelledRule), "a rule with a session label counts as a rule")
check(!ClaudeFooter.isRule("── not a rule, just a sentence that starts with dashes and goes on ──"), "a sentence is not a rule")
check(ClaudeFooter.snapshot(fromPane: realPane(prompt: "hi")).prompt == "hi", "prompt under a labelled rule is read")
check(
    ClaudeFooter.voiceState(fromPane: realPane(footer: "listening… · tap to send")) == .recording,
    "footer row 1: tap recording")
check(ClaudeFooter.voiceState(fromPane: realPane(footer: "listening…")) == .recording, "footer row 1: hold recording")
check(ClaudeFooter.voiceState(fromPane: realPane(footer: "processing…")) == .processing, "footer row 1: processing")
check(
    ClaudeFooter.voiceState(fromPane: realPane(footer: "⏵⏵ bypass permissions on (shift+tab to cycle) · ← 2 agents")) == .idle,
    "footer row 1: idle with other hints")

// MARK: Feedback sounds (loaded only, never played)

check(SoundCatalog.makeSound("synth.tick") != nil, "synthesized tick sound loads")
check(SoundCatalog.makeSound("synth.tock") != nil, "synthesized tock sound loads")
if let tick = SoundCatalog.makeSound("synth.tick") {
    check(abs(tick.duration - 0.06) < 0.01, "synthesized sound has the expected length (\(tick.duration) s)")
}
check(SoundCatalog.makeSound("system.Tink") != nil, "system sound Tink loads")
check(SoundCatalog.makeSound("system.../x") == nil, "sound ids cannot escape the sounds folder")
check(SoundCatalog.makeSound("bogus") == nil, "unknown sound id is ignored")
let soundIDs = Set(SoundCatalog.options.map(\.id))
check(
    soundIDs.contains(AppSettings.defaultStartSound) && soundIDs.contains(AppSettings.defaultStopSound),
    "default start/stop sounds are in the picker")

// MARK: Press logic on a raw pane (no Claude Code screen: blind mode)

let tapConfig = ClaudeVoiceConfig(mode: .tap, autoSubmit: false)
let holdConfig = ClaudeVoiceConfig(mode: .hold, autoSubmit: false)
let space: UInt8 = 0x20

let blind = PushToTalkController(tmux: raw, minHoldSeconds: 0.3)
blind.voiceConfigProvider = { tapConfig }
blind.checkPaneState = false
blind.tapStartCooldown = 0
var recordingChanges: [Bool] = []
var problems: [String] = []
blind.onRecordingChange = { recordingChanges.append($0) }
blind.onProblem = { problems.append($0) }

/// Runs `body`, lets tmux deliver, and returns the bytes that arrived in the raw pane.
func rawScenario(settle: TimeInterval = 0.8, _ body: () -> Void) -> [UInt8] {
    let before = capturedBytes().count
    body()
    wait(settle)
    return Array(capturedBytes().dropFirst(before))
}

var bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.1)
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "short tap (0.1 s) sends nothing")

recordingChanges = []
bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.6)
    blind.handle(.hotkeyUp)
}
check(bytes == [space, space], "long press (0.6 s) sends exactly two Spaces")
check(recordingChanges == [true, false], "recording indicator goes on, then off")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: false))
    wait(0.6)
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "press with other modifiers held sends nothing")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.1)
    blind.handle(.otherInput)
    wait(0.5)
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "other key during the hold window cancels (chord)")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.5)
    blind.handle(.otherInput)
    wait(0.1)
    blind.handle(.hotkeyUp)
}
check(bytes == [space, space], "other key after recording started still sends the stop Space")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    blind.handle(.hotkeyDown(alone: true))
    wait(0.5)
    blind.handle(.hotkeyUp)
    blind.handle(.hotkeyUp)
}
check(bytes == [space, space], "duplicate down/up events do not double-send")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.5)
    blind.finishNow()
}
check(bytes == [space, space], "finishNow (quit/hotkey change) sends the stop Space")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.1)
    blind.finishNow()
}
check(bytes.isEmpty, "finishNow during the hold window sends nothing")

problems = []
blind.tmux = missing
bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.5)
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "missing session: nothing is sent")
check(problems.count == 1 && problems[0].contains("cva-no-such-session"), "missing session: one problem reported")
blind.tmux = raw

problems = []
blind.voiceConfigProvider = { ClaudeVoiceConfig(mode: .disabled, autoSubmit: false) }
bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    wait(0.5)
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "voice off in Claude Code: nothing is sent")
check(problems.count == 1 && problems[0].contains("Voice mode is off"), "voice off: one problem reported")
blind.voiceConfigProvider = { tapConfig }

blind.minHoldSeconds = 0
recordingChanges = []
bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: true))
    blind.handle(.hotkeyUp)
}
check(bytes == [space, space], "0 s: an instant tap still sends start and stop Spaces")
check(recordingChanges == [true, false], "0 s: recording indicator goes on, then off")

bytes = rawScenario {
    blind.handle(.hotkeyDown(alone: false))
    blind.handle(.hotkeyUp)
}
check(bytes.isEmpty, "0 s: press with other modifiers held still sends nothing")

// With the screen check on but no Claude Code prompt box visible, the stop is
// still sent, so a recording can never be left running.
let blindChecked = PushToTalkController(tmux: raw, minHoldSeconds: 0)
blindChecked.voiceConfigProvider = { tapConfig }
blindChecked.tapStartCooldown = 0
bytes = rawScenario(settle: 1.5) {
    blindChecked.handle(.hotkeyDown(alone: true))
    wait(0.3)
    blindChecked.handle(.hotkeyUp)
}
check(bytes == [space, space], "unreadable screen: start and stop are both sent")

// MARK: Tap mode against the fake Claude Code

struct FakeEvent {
    let time: Double
    let name: String
}

func fakeEvents(_ log: String, since: Double = 0) -> [FakeEvent] {
    let text = (try? String(contentsOf: workDir.appendingPathComponent("\(log).log"), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let time = Double(parts[0]), time >= since else { return nil }
        return FakeEvent(time: time, name: String(parts[1]))
    }
}

func names(_ events: [FakeEvent]) -> [String] { events.map(\.name) }

func fakeState(_ log: String) -> String {
    var state = "idle"
    for event in fakeEvents(log) {
        switch event.name {
        case "start": state = "recording"
        case "stop": state = "transcribing"
        case "idle": state = "idle"
        default: break
        }
    }
    return state
}

let now = { Date().timeIntervalSince1970 }
let tapPane = client("cva-tap")

let initial = tapPane.paneSnapshot()
check(initial.state == .idle && initial.prompt == "", "fake pane reads as idle with an empty prompt (decoy ignored)")

// Reproduce the reported bug with the old behaviour: start and stop Spaces
// sent 20 ms apart. Claude Code treats the second as key repeat.
var t0 = now()
_ = tapPane.sendSpace()
Thread.sleep(forTimeInterval: 0.02)
_ = tapPane.sendSpace()
wait(0.5)
check(
    fakeState("tap") == "recording" && names(fakeEvents("tap", since: t0)) == ["start", "repeat"],
    "bug reproduced: a stop 20 ms after the start is ignored and recording keeps going")
check(tapPane.paneVoiceState() == .recording, "the stuck recording is visible in the footer")
// Clean up by hand, then let the fake's 2 s toggle window pass.
_ = tapPane.sendSpace()
wait(2.6)
check(fakeState("tap") == "idle", "fake reset to idle")

let tap = PushToTalkController(tmux: tapPane, minHoldSeconds: 0)
tap.voiceConfigProvider = { tapConfig }
var tapProblems: [String] = []
var tapRecording: [Bool] = []
tap.onProblem = { tapProblems.append($0) }
tap.onRecordingChange = { tapRecording.append($0) }

t0 = now()
tap.handle(.hotkeyDown(alone: true))
wait(0.02)
tap.handle(.hotkeyUp)
wait(1.8)
var events = fakeEvents("tap", since: t0)
check(names(events) == ["start", "stop", "idle"], "fixed: a 20 ms tap gives start, stop, idle (\(names(events)))")
if events.count >= 2 {
    check(events[1].time - events[0].time >= 0.45, "fixed: the stop comes at least 0.5 s after the start")
}
check(fakeState("tap") == "idle" && tapRecording == [true, false], "fixed: nothing left recording")

// Rapid taps, including presses while Claude Code is still transcribing.
wait(2.1)
t0 = now()
for _ in 0..<5 {
    tap.handle(.hotkeyDown(alone: true))
    wait(0.04)
    tap.handle(.hotkeyUp)
    wait(0.1)
}
wait(5.0)
events = fakeEvents("tap", since: t0)
let starts = names(events).filter { $0 == "start" }.count
let stops = names(events).filter { $0 == "stop" }.count
check(fakeState("tap") == "idle", "rapid taps: Claude Code ends idle, not recording (\(names(events)))")
check(starts == stops && starts >= 1, "rapid taps: every start has its stop")
check(!names(events).contains("typed-space") && !names(events).contains("repeat"), "rapid taps: no stray or repeat Spaces")

// A press soon after the previous stop waits out Claude Code's 0.7 s window.
wait(2.1)
t0 = now()
tap.handle(.hotkeyDown(alone: true))
wait(0.6)
tap.handle(.hotkeyUp)
wait(0.3)
tap.handle(.hotkeyDown(alone: true))
wait(1.5)
tap.handle(.hotkeyUp)
wait(2.0)
events = fakeEvents("tap", since: t0)
check(
    names(events).filter { $0 == "start" }.count == 2 && !names(events).contains("cooldown-ignored"),
    "a quick second press is held until Claude Code accepts it (\(names(events)))")
check(fakeState("tap") == "idle", "quick second press: ends idle")

// Already recording (started by hand): the press adopts it and only stops it.
wait(2.1)
_ = tapPane.sendSpace()
wait(0.3)
t0 = now()
tap.handle(.hotkeyDown(alone: true))
wait(0.6)
tap.handle(.hotkeyUp)
wait(1.5)
events = fakeEvents("tap", since: t0)
check(names(events) == ["stop", "idle"], "already recording: the app sends only the stop (\(names(events)))")

// A stop Space that gets lost is retried exactly once.
let lossyPane = client("cva-tap-lossy")
let lossy = PushToTalkController(tmux: lossyPane, minHoldSeconds: 0)
lossy.voiceConfigProvider = { tapConfig }
t0 = now()
lossy.handle(.hotkeyDown(alone: true))
wait(0.8)
lossy.handle(.hotkeyUp)
wait(3.0)
events = fakeEvents("tap-lossy", since: t0)
check(names(events) == ["start", "ignored-stop", "stop", "idle"], "lost stop: one retry, then idle (\(names(events)))")

// MARK: Hold mode against the fake Claude Code

let holdPane = client("cva-hold")
let hold = PushToTalkController(tmux: holdPane, minHoldSeconds: 0)
hold.voiceConfigProvider = { holdConfig }
var holdRecording: [Bool] = []
hold.onRecordingChange = { holdRecording.append($0) }

t0 = now()
hold.handle(.hotkeyDown(alone: true))
wait(1.0)
hold.handle(.hotkeyUp)
wait(3.0)
events = fakeEvents("hold", since: t0)
check(
    names(events) == ["start", "stop", "idle", "submit:hello from fake"],
    "hold: recording while held, then Enter once the transcript is in (\(names(events)))")
check(holdPane.paneSnapshot().prompt == "", "hold: prompt is empty afterwards")
check(holdRecording == [true, false], "hold: recording indicator goes on, then off")

t0 = now()
hold.handle(.hotkeyDown(alone: true))
wait(0.03)
hold.handle(.hotkeyUp)
wait(2.5)
events = fakeEvents("hold", since: t0)
check(!names(events).contains { $0.hasPrefix("submit") || $0 == "enter-empty" }, "hold, quick tap: no Enter (\(names(events)))")
check(holdPane.paneSnapshot().prompt == "", "hold, quick tap: no stray spaces left in the prompt")

// Slow transcription (3 s): the app must keep waiting and still press Enter.
let slowPane = client("cva-hold-slow")
let holdSlow = PushToTalkController(tmux: slowPane, minHoldSeconds: 0)
holdSlow.voiceConfigProvider = { holdConfig }
t0 = now()
holdSlow.handle(.hotkeyDown(alone: true))
wait(1.0)
holdSlow.handle(.hotkeyUp)
wait(5.5)
events = fakeEvents("hold-slow", since: t0)
check(
    names(events) == ["start", "stop", "idle", "submit:hello from fake"],
    "hold, 3 s transcription: Enter still sent once the text is in (\(names(events)))")

// Same controller, as in the app: a new press cancels any Enter still pending.
hold.voiceConfigProvider = { ClaudeVoiceConfig(mode: .hold, autoSubmit: true) }
t0 = now()
hold.handle(.hotkeyDown(alone: true))
wait(1.0)
hold.handle(.hotkeyUp)
wait(2.5)
events = fakeEvents("hold", since: t0)
check(!names(events).contains { $0.hasPrefix("submit") }, "hold with auto-submit: the app does not press Enter")
_ = holdPane.sendEnter()  // clean up the transcript the fake left in the prompt
wait(0.3)

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
