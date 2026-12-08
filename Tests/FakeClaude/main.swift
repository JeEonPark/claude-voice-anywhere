// A small stand-in for Claude Code's voice dictation, used by the self-test so
// it never has to touch a real Claude Code session or a microphone. It
// models the rules the app depends on, taken from Claude Code 2.1.333's code:
//
// Tap mode
//   - A Space within 120 ms of the previous Space is key repeat: no toggle.
//   - Idle: a Space starts recording if the last toggle was >= 2 s ago; if it
//     was 0.7-2 s ago the start is deferred by 120 ms (cancelled by another
//     key); if it was < 0.7 s ago the Space is swallowed. With text in the
//     prompt the Space is just typed.
//   - Recording: a Space stops; "Transcribing…" for a while, then idle.
//   - Transcribing: a Space is typed into the prompt.
// Hold mode
//   - Idle: Spaces in a row; the first two are typed into the prompt, the
//     fifth starts recording and removes the typed ones ("keep holding…" in
//     between). Recording ends 200 ms after the last Space, then
//     "Transcribing…", then the transcript is put into the prompt.
// Enter submits the prompt (logged), or does nothing if it is empty.
//
// The screen has Claude Code's shape: output, a rule with the session name in
// it ("──── secretary-a4 ─"), the "❯" prompt, a plain rule, then the footer. A
// decoy line above the prompt box contains the indicator texts, to prove the
// app only reads the footer. Footer style "row1" is what Claude Code usually
// shows ("listening… · tap to send", "processing…"); "right" is its other
// variant ("● REC · tap to send", "Transcribing…").
//
// Usage: fake-claude <logFile> <tap|hold> <processingSeconds> <ignoreFirstStop 0|1> <row1|right>

import Foundation

let args = CommandLine.arguments
guard args.count == 6 else {
    FileHandle.standardError.write(
        "usage: fake-claude <logFile> <tap|hold> <processingSeconds> <ignoreFirstStop 0|1> <row1|right>\n".data(using: .utf8)!)
    exit(2)
}
let logURL = URL(fileURLWithPath: args[1])
let holdMode = args[2] == "hold"
let processingSeconds = Double(args[3]) ?? 0.4
var ignoreNextStop = args[4] == "1"
let rowOneStyle = args[5] != "right"
let transcript = "hello from fake"

enum State { case idle, recording, processing }
var state = State.idle
var prompt = ""
var lastSpaceAt = -Double.infinity
var lastToggleAt = -Double.infinity  // Claude Code's "Z": last Space handled while not idle
var deferredStart: DispatchWorkItem?
var recordingStartedAt = 0.0
var releaseTimer: DispatchWorkItem?
var holdBurst = 0
var holdTyped = 0

func now() -> Double { Date().timeIntervalSince1970 }

func log(_ event: String) {
    let line = String(format: "%.3f %@\n", now(), event)
    guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
    handle.seekToEndOfFile()
    handle.write(line.data(using: .utf8)!)
    try? handle.close()
}

func render() {
    let rule = String(repeating: "─", count: 60)
    let topRule = String(repeating: "─", count: 44) + " secretary-a4 ─"
    let footer: String
    switch state {
    case .idle:
        footer = holdMode && holdBurst >= 2 && now() - lastSpaceAt < 0.3 ? "  keep holding…" : "  ⏵⏵ bypass permissions on (shift+tab to cycle)"
    case .recording:
        footer = holdMode ? "  listening…" : (rowOneStyle ? "  listening… · tap to send" : "  ● REC · tap to send")
    case .processing: footer = rowOneStyle ? "  processing…" : "  Transcribing…"
    }
    let screen =
        "\u{1B}[2J\u{1B}[H" + "fake claude. decoy: ● REC · tap to send / Transcribing… / listening…\r\n\r\n"
        + topRule + "\r\n❯ " + prompt + "\r\n" + rule + "\r\n" + footer + "\r\n"
    FileHandle.standardOutput.write(screen.data(using: .utf8)!)
}

func startRecording() {
    state = .recording
    recordingStartedAt = now()
    log("start")
}

func finishRecording() {
    state = .processing
    log("stop")
    let recordedFor = now() - recordingStartedAt
    DispatchQueue.main.asyncAfter(deadline: .now() + processingSeconds) {
        guard state == .processing else { return }
        state = .idle
        // Hold mode puts the transcript into the prompt; tap mode sends it.
        if holdMode && recordedFor >= 0.3 { prompt += transcript }
        log("idle")
        render()
    }
}

func armHoldRelease() {
    releaseTimer?.cancel()
    let work = DispatchWorkItem {
        guard state == .recording else { return }
        finishRecording()
        render()
    }
    releaseTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
}

func handleSpace() {
    let t = now()
    deferredStart?.cancel()
    deferredStart = nil
    let isRepeat = t - lastSpaceAt < 0.12
    lastSpaceAt = t

    if holdMode {
        switch state {
        case .recording:
            armHoldRelease()
        case .processing:
            log("ignored")
        case .idle:
            holdBurst = isRepeat ? holdBurst + 1 : 1
            if holdBurst <= 2 {
                prompt += " "
                holdTyped += 1
            }
            if holdBurst >= 5 {
                prompt.removeLast(min(holdTyped, prompt.count))
                holdTyped = 0
                holdBurst = 0
                startRecording()
                armHoldRelease()
            }
        }
        return
    }

    if isRepeat {
        lastToggleAt = t
        log("repeat")
        return
    }
    switch state {
    case .idle:
        if !prompt.isEmpty {
            prompt += " "
            log("typed-space")
            return
        }
        let since = t - lastToggleAt
        if since >= 2.0 {
            startRecording()
        } else if since >= 0.7 {
            log("deferred")
            let work = DispatchWorkItem {
                guard state == .idle else { return }
                startRecording()
                render()
            }
            deferredStart = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        } else {
            log("cooldown-ignored")
        }
    case .recording:
        lastToggleAt = t
        if ignoreNextStop {
            ignoreNextStop = false
            log("ignored-stop")
            return
        }
        finishRecording()
    case .processing:
        lastToggleAt = t
        prompt += " "
        log("typed-space")
    }
}

func handleEnter() {
    deferredStart?.cancel()
    deferredStart = nil
    let text = prompt.trimmingCharacters(in: .whitespaces)
    if text.isEmpty {
        log("enter-empty")
    } else {
        log("submit:\(text)")
    }
    prompt = ""
    holdTyped = 0
}

// Raw mode so every key arrives immediately and is not echoed.
var term = termios()
if tcgetattr(STDIN_FILENO, &term) == 0 {
    cfmakeraw(&term)
    tcsetattr(STDIN_FILENO, TCSANOW, &term)
}

render()
log("ready")

let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
input.setEventHandler {
    var buffer = [UInt8](repeating: 0, count: 64)
    let count = read(STDIN_FILENO, &buffer, buffer.count)
    if count <= 0 { exit(0) }
    for byte in buffer[0..<count] {
        if byte == 0x20 { handleSpace() } else if byte == 0x0D || byte == 0x0A { handleEnter() }
        render()
    }
}
input.resume()
dispatchMain()
