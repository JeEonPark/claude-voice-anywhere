# Claude Voice Anywhere

A small macOS menu-bar app for push-to-talk into a Claude Code session running
in tmux, from any app.

Claude Code voice dictation in tap mode (`/voice tap`) starts recording on one
Space (with an empty prompt) and stops and sends on a second Space. This app
watches a global hotkey:

- **hold** the hotkey (default: **Right Option** on its own) for at least
  `minHoldSeconds` (default 0.3 s) → sends one `Space` to the tmux target
- **release** it → sends the second `Space`

Presses shorter than `minHoldSeconds` send nothing. Once the first Space has
gone out, the second one is always sent on release (also when quitting or
reloading the config mid-press). If another key, modifier or mouse button is
used during the hold window, it counts as a chord and nothing is sent.

Before the first Space the app runs `tmux has-session -t <target>`. If the
session does not exist, it shows a notification and sends nothing.

tmux is run with Foundation `Process` and an argument array, never a shell:

```
/opt/homebrew/bin/tmux has-session -t mykanban-secretary
/opt/homebrew/bin/tmux send-keys -t mykanban-secretary Space
```

No network access, no sockets of its own, no third-party packages.

## Build

```sh
./build.sh
```

Produces `build/Claude Voice Anywhere.app` (ad-hoc signed). The app icon is
drawn in code by `Tools/IconRenderer` and converted with `iconutil`.

## Start and quit

```sh
open "build/Claude Voice Anywhere.app"
```

Quit from the menu-bar icon → **Quit**. (Or `osascript -e 'quit app "Claude Voice Anywhere"'`.)

Menu-bar icon states:

| Icon | Meaning |
| --- | --- |
| outline mic | ready |
| red filled mic | recording (first Space sent) |
| mic with slash | waiting for the Input Monitoring / Accessibility permission |
| warning triangle (3 s) | a problem, e.g. the tmux session was not found |

## Permissions

Grant these yourself in **System Settings → Privacy & Security**:

- **Input Monitoring**: required. Turn on *Claude Voice Anywhere*. The app
  asks macOS to list itself there on first launch. If macOS offers
  *Quit & Reopen*, accept it. The icon changes from the slashed mic to the
  outline mic once the key listener runs.
- **Accessibility**: only needed if you set a non-modifier hotkey (F13–F20,
  JIS Kana/Eisu, `keyCode:N`). Those keys are swallowed so they do not type
  into the focused app, which needs an active event tap.
- **Notifications**: allow when asked, so a missing tmux session shows a banner.

The signature is ad-hoc, so macOS ties the permission to this exact build.
After a rebuild, remove the old entry in the privacy pane (–) and add or enable
it again.

## Config

`~/.config/claude-voice-anywhere/config.json` is created with defaults on first
launch. Menu → **Open config** opens it; **Reload config** applies changes.

```json
{
  "hotkey": "rightOption",
  "tmuxTarget": "mykanban-secretary",
  "tmuxPath": "/opt/homebrew/bin/tmux",
  "tmuxSocketName": "",
  "minHoldSeconds": 0.3
}
```

| Key | Meaning |
| --- | --- |
| `hotkey` | `rightOption`, `leftOption`, `rightCommand`, `leftCommand`, `rightControl`, `leftControl`, `rightShift`, `leftShift`, `fn`, `f13`…`f20`, `jisKana`, `jisEisu`, or `keyCode:N` |
| `tmuxTarget` | passed to `tmux -t` (session name, or `session:window.pane`) |
| `tmuxPath` | absolute path to the tmux binary |
| `tmuxSocketName` | empty = default tmux server; otherwise passed as `tmux -L <name>` |
| `minHoldSeconds` | minimum hold before the first Space (0.05–5) |

Invalid values fall back to the defaults and are shown in the menu.

## Logs

```sh
log stream --predicate 'subsystem == "local.ClaudeVoiceAnywhere"' --level info
```

## Self-test

```sh
./Tests/run-selftest.sh
```

Drives the push-to-talk logic with synthetic key events against a throwaway
tmux server on its own socket (`-L cva-selftest-<pid>`) and counts the Spaces
that arrive. It never touches the default tmux server. The real event tap
needs a physical key press and is not covered.

## Start at login (optional, not set up)

Nothing is installed as a login item or launch agent. To start it at login:

1. Optionally copy the app to `~/Applications` first (then grant the
   permissions to that copy).
2. System Settings → General → **Login Items & Extensions** → *Open at Login*
   → **+** → choose *Claude Voice Anywhere.app*.
