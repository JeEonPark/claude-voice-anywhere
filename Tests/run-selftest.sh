#!/bin/bash
# Runs the push-to-talk self-test against a throwaway tmux server on its own
# socket (-L), so the real tmux server and its sessions are never touched.
# Claude Code is played by Tests/FakeClaude (no real Claude Code, no microphone).
set -euo pipefail

cd "$(dirname "$0")/.."

TMUX_BIN="${TMUX_BIN:-/opt/homebrew/bin/tmux}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/cva-selftest.XXXXXX")"
SOCKET="cva-selftest-$$"
CAPTURE="$WORK/captured-bytes"

cleanup() {
    "$TMUX_BIN" -L "$SOCKET" kill-server 2>/dev/null || true
    # kill-server can leave the socket file behind; remove only our own.
    rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCKET"
    # The self-test uses a UserDefaults suite named after the socket.
    rm -f "$HOME/Library/Preferences/$SOCKET.plist"
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> Compiling self-test and fake Claude Code"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$WORK/selftest" \
    Sources/Config.swift Sources/HotkeyMonitor.swift Sources/MouseChord.swift Sources/TmuxClient.swift \
    Sources/PushToTalkController.swift Sources/ClaudeVoiceSettings.swift Sources/ClaudeFooter.swift \
    Sources/Sounds.swift Tests/SelfTest/main.swift
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$WORK/fake-claude" \
    Tests/FakeClaude/main.swift

echo "==> Starting isolated tmux server (socket $SOCKET)"
: >"$CAPTURE"
: >"$WORK/tap.log"
: >"$WORK/tap-lossy.log"
: >"$WORK/hold.log"
: >"$WORK/hold-slow.log"
# cva-raw: the tty is in raw mode and every received byte is appended to $CAPTURE.
"$TMUX_BIN" -L "$SOCKET" -f /dev/null new-session -d -s cva-raw -x 80 -y 24 \
    "stty raw -echo; exec cat >>'$CAPTURE'"
"$TMUX_BIN" -L "$SOCKET" new-session -d -s cva-tap -x 80 -y 24 \
    "exec '$WORK/fake-claude' '$WORK/tap.log' tap 0.4 0 row1"
"$TMUX_BIN" -L "$SOCKET" new-session -d -s cva-tap-lossy -x 80 -y 24 \
    "exec '$WORK/fake-claude' '$WORK/tap-lossy.log' tap 0.4 1 right"
"$TMUX_BIN" -L "$SOCKET" new-session -d -s cva-hold -x 80 -y 24 \
    "exec '$WORK/fake-claude' '$WORK/hold.log' hold 0.4 0 row1"
"$TMUX_BIN" -L "$SOCKET" new-session -d -s cva-hold-slow -x 80 -y 24 \
    "exec '$WORK/fake-claude' '$WORK/hold-slow.log' hold 3.0 0 row1"
sleep 0.7

"$WORK/selftest" "$TMUX_BIN" "$SOCKET" "$CAPTURE" "$WORK"
