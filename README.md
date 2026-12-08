# Claude Voice Anywhere

A small macOS menu-bar app for push-to-talk into a Claude Code session running
in tmux, from any app.

Claude Code voice dictation in tap mode (`/voice tap`) starts recording on one
Space (with an empty prompt) and stops and sends on a second Space. This app
watches a global hotkey:

- **hold** the hotkey (default: **Right ⌥ Option** on its own) for at least the
  minimum hold time (default 0.3 s) → sends one `Space` to the tmux target
- **release** it → sends the second `Space`

Presses shorter than the minimum hold send nothing. Once the first Space has
gone out, the second one is always sent on release (also when quitting or
changing the hotkey mid-press). If another key, modifier or mouse button is
used during the hold window, it counts as a chord and nothing is sent.

Before the first Space the app checks that the session exists. If it does not,
it shows a notification and sends nothing. tmux is run with Foundation
`Process` and an argument array, never a shell. Targets are matched exactly
(`=name`), so a missing session is never confused with another session whose
name starts the same way:

```
/opt/homebrew/bin/tmux has-session -t =mykanban-secretary
/opt/homebrew/bin/tmux send-keys -t =mykanban-secretary: Space
```

No network access, no sockets of its own, no third-party packages.

## Build

```sh
./build.sh
```

Produces `build/Claude Voice Anywhere.app` (ad-hoc signed, macOS 14+). The app
icon is drawn in code by `Tools/IconRenderer` and converted with `iconutil`.

## Start and quit

```sh
open "build/Claude Voice Anywhere.app"
```

Quit from the menu-bar icon → **Quit**, or `pkill -x ClaudeVoiceAnywhere`
from a terminal. Both send the stop Space first if a recording is in progress.
Opening the app again while it runs shows the Settings window.

Menu-bar icon states:

| Icon | Meaning |
| --- | --- |
| outline mic | ready |
| red filled mic | recording (first Space sent) |
| mic with slash | waiting for the Input Monitoring / Accessibility permission |
| warning triangle (3 s) | a problem, e.g. the tmux session was not found |

## Settings

Menu-bar icon → **Settings…** (⌘,). Every change applies immediately (the
hotkey is re-registered on the spot) and is saved in UserDefaults
(`local.ClaudeVoiceAnywhere`). There is no file to edit.

- **Hotkey**: click the field, then press the key. A single modifier on its
  own works (right ⌥, right ⌘, left/right ⌃ ⇧, fn), as do F1–F20 and the JIS
  かな/英数 keys. Keys that type text are refused. Esc or Cancel stops
  recording. Push-to-talk is paused while recording, so nothing is sent.
- **Minimum hold**: slider, 0.1–1.0 s (default 0.3 s).
- **tmux session**: picker filled from `tmux list-sessions` with a refresh
  button, plus a free-text **Target** field (`session` or
  `session:window.pane`). Default `mykanban-secretary`. A status line says
  whether the target is running.
- **Permissions**: shows whether Input Monitoring, Accessibility and
  Notifications are granted, with buttons that open the right System
  Settings pane, and whether the key listener is running.
- **Advanced** (collapsed): tmux path, optional tmux `-L` socket name,
  Restore Defaults.

The first version used `~/.config/claude-voice-anywhere/config.json`. If that
file exists, it is imported once on first launch and then ignored; it can be
deleted.

## Permissions

Grant these yourself in **System Settings → Privacy & Security**:

- **Input Monitoring**: required. Turn on *Claude Voice Anywhere*. The app
  asks macOS to list itself there on first launch. If macOS offers
  *Quit & Reopen*, accept it. The app also notices the grant by itself within
  a couple of seconds.
- **Accessibility**: only needed for a non-modifier hotkey (F-keys, かな/英数).
  Those keys are swallowed so they do not reach the focused app, which needs
  an active event tap.
- **Notifications** (System Settings → Notifications): optional; shows a
  banner when the tmux session is missing. Without it the menu-bar icon still
  flashes a warning and the menu shows the last problem.

The signature is ad-hoc, so macOS ties the permission to this exact build.
After a rebuild, remove the old entry in the privacy pane (–) and switch the
new one on again.

## Logs

```sh
/usr/bin/log stream --predicate 'subsystem == "local.ClaudeVoiceAnywhere"' --level info
```

## Self-test

```sh
./Tests/run-selftest.sh
```

Drives the push-to-talk logic with synthetic key events against a throwaway
tmux server on its own socket (`-L cva-selftest-<pid>`) and counts the Spaces
that arrive. It also covers key parsing, exact target matching, the session
list and the settings storage/import. It never touches the default tmux
server. The real event tap needs a physical key press and is not covered.

## Start at login (optional, not set up)

Nothing is installed as a login item or launch agent. To start it at login:

1. Optionally copy the app to `~/Applications` first (then grant the
   permissions to that copy).
2. System Settings → General → **Login Items & Extensions** → *Open at Login*
   → **+** → choose *Claude Voice Anywhere.app*.
