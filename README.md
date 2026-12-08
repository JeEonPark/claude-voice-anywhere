# Claude Voice Anywhere

A small macOS menu-bar app for push-to-talk into a Claude Code session running
in tmux, from any app.

Claude Code voice dictation in tap mode (`/voice tap`) starts recording on one
Space (with an empty prompt) and stops and sends on a second Space. This app
watches a global hotkey:

- **hold** the hotkey (default: **Right ⌥ Option** on its own) for at least the
  minimum hold time (default 0.3 s, can be 0) → sends one `Space` to the tmux
  target and plays a short start sound ("tick")
- **release** it → sends the second `Space` and plays a stop sound ("tock")

Presses shorter than the minimum hold send nothing and stay silent. With a
minimum hold of 0 s every press starts right away. Once the first Space has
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

## Build and install

```sh
./build.sh              # build, quit the running app, install to /Applications, relaunch
./build.sh --no-install # build the staging copy only
```

The bundle is assembled in `build/stage.noindex/` (Spotlight skips `.noindex`
folders, and there is a `.metadata_never_index` marker). The staging copy is
unregistered from LaunchServices (`lsregister -u`) and deleted after install,
so only `/Applications/Claude Voice Anywhere.app` appears in Launchpad / the
app library. The running app is quit with SIGTERM (which still sends a pending
stop Space) and the script stops if it does not exit; it never force-kills, and
it only replaces a bundle whose identifier is `local.ClaudeVoiceAnywhere`.

Ad-hoc signed, macOS 14+. The app icon is drawn in code by
`Tools/IconRenderer` and converted with `iconutil`.

## Start and quit

```sh
open "/Applications/Claude Voice Anywhere.app"
```

Quit from the menu-bar icon → **Quit**, or `pkill -x ClaudeVoiceAnywhere`.
Both send the stop Space first if a recording is in progress. Opening the app
again while it runs shows the Settings window.

Menu-bar icon states:

| Icon | Meaning |
| --- | --- |
| outline mic | ready |
| red filled mic | recording (first Space sent) |
| mic with slash | waiting for the Input Monitoring / Accessibility permission |
| warning triangle (3 s) | a problem, e.g. the tmux session was not found |

## Settings window

Menu-bar icon → **Settings…** (⌘,). Every change applies immediately (the hotkey
is re-registered on the spot) and is saved in UserDefaults
(`local.ClaudeVoiceAnywhere`). There is no file to edit.

- **Readiness**: checklist with ✓ / ! and a fix button per line: Input
  Monitoring, Accessibility (marked "not needed" when the hotkey does not need
  it), tmux session running, and Claude Code voice mode = tap. The voice mode
  is read from `~/.claude/settings.json` (only `voice.enabled`, `voice.mode`
  and the older `voiceEnabled`; the file is never written). If it is not tap,
  the row says "Type `/voice tap` in Claude Code." with a copy button.
- **How to use**: hold → speak → release → sent.
- **Hotkey**: recorder (click, then press one key; single modifiers such as
  right ⌥ work, as do F1–F20 and JIS かな/英数; keys that type text are
  refused; push-to-talk is paused while recording) and the minimum hold
  slider (0.0–1.0 s).
- **Target**: picker from `tmux list-sessions` with refresh, plus free text.
- **Sounds**: on/off, start and stop sound (three tones synthesized in code
  plus the macOS system sounds) with preview buttons, volume.
- **Advanced** (collapsed): tmux path, tmux `-L` socket, notification status,
  restore defaults.

The first version used `~/.config/claude-voice-anywhere/config.json`. If that
file exists, it is imported once on first launch and then ignored.

## Permissions

Grant these yourself in **System Settings → Privacy & Security**:

- **Input Monitoring**: needed for modifier hotkeys (Right ⌥ etc.).
- **Accessibility**: needed for F-key and かな/英数 hotkeys (they are
  swallowed so they do not reach the focused app). It also works for modifier
  hotkeys.
- **Notifications** (System Settings → Notifications, optional): banner when
  the tmux session is missing. Without it the icon flashes a warning and the
  menu shows the last problem.

The signature is ad-hoc, so macOS ties each grant to one build. After every
`./build.sh`, remove the old entry in the privacy pane (–) and switch the new
one on again.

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
that arrive, including the 0 s minimum hold. It also covers key parsing, exact
target matching, the session list, settings storage/import, the voice-mode
reader and loading (not playing) the sounds. It never touches the default tmux
server. The real event tap needs a physical key press and is not covered.

## Start at login (optional, not set up)

Nothing is installed as a login item or launch agent. To start it at login:
System Settings → General → **Login Items & Extensions** → *Open at Login*
→ **+** → choose `/Applications/Claude Voice Anywhere.app`.
