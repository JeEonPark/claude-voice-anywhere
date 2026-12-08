// Self-test for the push-to-talk logic and tmux plumbing, without an event tap.
// Drives PushToTalkController with synthetic HotkeyEvents against an isolated
// tmux server (see Tests/run-selftest.sh) and counts the bytes that arrive in
// the test pane. Never talks to the default tmux server.
//
// Usage: selftest <tmuxPath> <socketName> <session> <capturedBytesFile>

import Foundation

let args = CommandLine.arguments
guard args.count == 5 else {
    print("usage: selftest <tmuxPath> <socketName> <session> <capturedBytesFile>")
    exit(2)
}
let tmuxPath = args[1]
let socketName = args[2]
let session = args[3]
let captureURL = URL(fileURLWithPath: args[4])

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

// MARK: tmux client

func client(_ target: String) -> TmuxClient {
    TmuxClient(executablePath: tmuxPath, socketName: socketName, target: target)
}
func isExists(_ status: TmuxClient.SessionStatus) -> Bool { if case .exists = status { return true }; return false }
func isMissing(_ status: TmuxClient.SessionStatus) -> Bool { if case .missing = status { return true }; return false }
func isFailed(_ status: TmuxClient.SessionStatus) -> Bool { if case .failed = status { return true }; return false }

let good = client(session)
let missing = client("cva-no-such-session")
check(isExists(good.sessionStatus()), "has-session finds test session")
check(isMissing(missing.sessionStatus()), "has-session reports missing session")
check(isMissing(client(String(session.dropLast(2))).sessionStatus()), "a prefix of the session name does not match")
check(isExists(client(session + ":0").sessionStatus()), "session:window target is accepted")
check(isFailed(client("").sessionStatus()), "empty target is refused")
check(isFailed(client("-x").sessionStatus()), "option-like target is refused")
check(!client("").sendSpace().succeeded, "send-keys with empty target is refused")
check(good.exactPaneTarget == "=\(session):", "session-only pane target is =name:")
check(client("s:1.2").exactPaneTarget == "=s:1.2" && client("s:1.2").exactSessionTarget == "=s", "window/pane target")
check(client("%3").exactPaneTarget == "%3", "pane id is passed through")
let badPath = TmuxClient(executablePath: "/nonexistent/tmux", socketName: socketName, target: session)
check(isFailed(badPath.sessionStatus()), "missing tmux binary is a failure, not a crash")
if case .success(let names) = good.listSessions() {
    check(names == [session], "list-sessions returns the test session")
} else {
    check(false, "list-sessions returns the test session")
}
let noServer = TmuxClient(executablePath: tmuxPath, socketName: socketName + "-none", target: session)
if case .success(let names) = noServer.listSessions() {
    check(names.isEmpty, "no tmux server means an empty session list")
} else {
    check(false, "no tmux server means an empty session list")
}

// MARK: Settings storage and one-time import of the old JSON config

let suiteName = socketName  // the script deletes ~/Library/Preferences/<socket>.plist afterwards
let suite = UserDefaults(suiteName: suiteName)!
let legacyURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cva-legacy-\(getpid()).json")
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
imported.hotkey = Hotkey.parse("f13")!
imported.minHoldSeconds = 0.25
SettingsStorage.save(imported, to: suite)
check(SettingsStorage.load(from: suite) == imported, "settings round-trip through UserDefaults")
suite.removePersistentDomain(forName: suiteName)
try? FileManager.default.removeItem(at: legacyURL)

// MARK: Push-to-talk scenarios

let controller = PushToTalkController(tmux: good, minHoldSeconds: 0.3)
var recordingChanges: [Bool] = []
var problems: [String] = []
controller.onRecordingChange = { recordingChanges.append($0) }
controller.onProblem = { problems.append($0) }

/// Runs `body`, lets tmux deliver, and returns the bytes that arrived.
func scenario(_ body: () -> Void) -> [UInt8] {
    let before = capturedBytes().count
    body()
    wait(0.6)
    return Array(capturedBytes().dropFirst(before))
}

let space: UInt8 = 0x20

var bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.1)
    controller.handle(.hotkeyUp)
}
check(bytes.isEmpty, "short tap (0.1 s) sends nothing")

recordingChanges = []
bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.6)
    controller.handle(.hotkeyUp)
}
check(bytes == [space, space], "long press (0.6 s) sends exactly two Spaces")
check(recordingChanges == [true, false], "recording indicator goes on, then off")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: false))
    wait(0.6)
    controller.handle(.hotkeyUp)
}
check(bytes.isEmpty, "press with other modifiers held sends nothing")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.1)
    controller.handle(.otherInput)
    wait(0.5)
    controller.handle(.hotkeyUp)
}
check(bytes.isEmpty, "other key during the hold window cancels (chord)")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.5)
    controller.handle(.otherInput)
    wait(0.1)
    controller.handle(.hotkeyUp)
}
check(bytes == [space, space], "other key after recording started still sends the stop Space")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    controller.handle(.hotkeyDown(alone: true))
    wait(0.5)
    controller.handle(.hotkeyUp)
    controller.handle(.hotkeyUp)
}
check(bytes == [space, space], "duplicate down/up events do not double-send")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.5)
    controller.finishNow()
}
check(bytes == [space, space], "finishNow (quit/reload) sends the stop Space")

bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.1)
    controller.finishNow()
}
check(bytes.isEmpty, "finishNow during the hold window sends nothing")

problems = []
controller.tmux = missing
bytes = scenario {
    controller.handle(.hotkeyDown(alone: true))
    wait(0.5)
    controller.handle(.hotkeyUp)
}
check(bytes.isEmpty, "missing session: nothing is sent")
check(problems.count == 1 && problems[0].contains("not found"), "missing session: one problem reported")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
