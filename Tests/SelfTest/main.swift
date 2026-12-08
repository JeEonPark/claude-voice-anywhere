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

// MARK: tmux client

let good = TmuxClient(executablePath: tmuxPath, socketName: socketName, target: session)
let missing = TmuxClient(executablePath: tmuxPath, socketName: socketName, target: "cva-no-such-session")
if case .exists = good.sessionStatus() { check(true, "has-session finds test session") } else {
    check(false, "has-session finds test session")
}
if case .missing = missing.sessionStatus() { check(true, "has-session reports missing session") } else {
    check(false, "has-session reports missing session")
}
let badPath = TmuxClient(executablePath: "/nonexistent/tmux", socketName: socketName, target: session)
if case .failed = badPath.sessionStatus() { check(true, "missing tmux binary is a failure, not a crash") } else {
    check(false, "missing tmux binary is a failure, not a crash")
}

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
