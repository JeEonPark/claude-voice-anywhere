# Claude Voice Anywhere

A small macOS menu-bar app for push-to-talk into a Claude Code session running
in tmux, from any app. Hold the hotkey (default **Right ⌥ Option** on its own),
speak, release.

The app follows Claude Code's own voice mode, read from
`~/.claude/settings.json` (`voice.mode`, read-only, fresh at every press), so
`/voice tap` or `/voice hold` in Claude Code switches the app too. If voice is
off there, the app sends nothing and says so.

## Tap mode (`/voice tap`)

One Space starts recording, a second Space stops and sends. Claude Code
2.1.333 has timing rules that made blind Spaces unreliable (from its code):

- a Space within **120 ms** of the previous one counts as key repeat, not as a
  toggle, so a quick stop was ignored and recording kept going;
- a start Space within **700 ms** of the previous Space is ignored (0.7–2 s:
  started after 120 ms);
- while **Transcribing…**, Space does not toggle.

So the app:

- waits at least 0.8 s after its previous Space before a start, and waits out
  "Transcribing…" (if the key is released meanwhile, nothing is sent);
- keeps at least 0.5 s (setting, min 0.2 s) between start and stop;
- reads the target pane read-only (`tmux capture-pane`) and looks at Claude
  Code's footer, below the prompt box only: `listening… · tap to send` (or
  `● REC · tap to send`) = recording, `processing…` (or `Transcribing…`) =
  processing, nothing = idle. The prompt box's top rule may carry a label such
  as the session name (`──── secretary-a4 ─`);
- does not send a start if it is already recording (adopts it), does not send
  a stop if it already stopped, and sends at most one extra Space if REC is
  still showing after the stop;
- if the screen is not a Claude Code prompt or shows an unknown indicator, it
  always sends the stop, so a recording is never left running.

## Hold mode (`/voice hold`)

Claude Code detects a held Space from key auto-repeat: 5 Spaces in a row start
recording ("keep holding…" in between), and recording ends 200 ms after the
last Space; the transcript then goes into the prompt. The app:

- sends Space every 40 ms (setting) while the hotkey is held, and stops on
  release (always finishing the first 6 so no stray spaces stay in the prompt);
- then watches the pane until dictation has finished and new text is in the
  prompt (and has stopped changing for 0.5 s), and presses **Enter** once. It
  never presses Enter for an empty or unchanged prompt, waits up to 10 s for
  slow transcription, and skips it if `voice.autoSubmit` is on;
- uses one `tmux send-keys` process per Space. A `tmux -C` control client
  would have to attach to the target session (a non-attached one exits at
  once), which changes that session's attached state.

## Mouse side buttons

Holding both side (thumb) buttons of the mouse together works like holding the
hotkey; releasing either one stops. It works next to the keyboard hotkey and
can be turned off in Settings → Hotkey.

- Any two extra buttons (number 3 and up) count, in either order.
- One button alone keeps its job (back / forward). Its press is held back for
  up to 120 ms to see whether the second one follows, so a normal click is
  delivered on release. If the second button comes later than that, talking
  still starts, but the app has already seen the first press.
- Buttons that the mouse itself or its driver turns into keystrokes do not
  arrive as mouse buttons and cannot be used. The log shows each button seen
  ("Extra mouse button N down").

## Both modes

- Presses shorter than the minimum hold (default 0.3 s, can be 0) send nothing.
- A press together with another key, modifier or mouse button is a chord and
  sends nothing.
- `tmux has-session -t =<session>` first; a missing session gives a
  notification and nothing is sent. Targets are matched exactly (`=name`).
- Sounds: start sound when recording starts, stop sound on release; silent
  when nothing was sent.
- tmux is run with Foundation `Process` and an argument array, never a shell.
  No network access, no sockets of its own, no third-party packages.

## Build and install

```sh
./build.sh              # build, quit the running app, install to /Applications, relaunch
./build.sh --no-install # build the staging copy only
```

The bundle is assembled in `build/stage.noindex/` (Spotlight skips it), then
installed to `/Applications/Claude Voice Anywhere.app`; the staging copy is
unregistered from LaunchServices and deleted, so Launchpad shows one app. The
running app is quit with SIGTERM (it still finishes a pending stop) and never
force-killed; only a bundle with id `local.ClaudeVoiceAnywhere` is replaced.
Ad-hoc signed, macOS 14+.

## Start and quit

```sh
open "/Applications/Claude Voice Anywhere.app"
```

Quit from the menu-bar icon → **Quit**, or `pkill -x ClaudeVoiceAnywhere`.

## Settings window

Menu-bar icon → **Settings…** (⌘,). Changes apply immediately and are saved in
UserDefaults (`local.ClaudeVoiceAnywhere`).

- **Readiness**: Input Monitoring, Accessibility, tmux session running, and
  Claude Code's voice mode (tap or hold), with fix buttons ("Copy /voice tap",
  "Copy /voice hold" when voice is off).
- **How to use**: steps for the detected mode.
- **Hotkey**: detected mode (read-only), hotkey recorder, minimum hold.
- **Target**: session picker from `tmux list-sessions` plus free text.
- **Sounds**: on/off, start/stop sound with preview, volume.
- **Advanced**: check Claude Code's screen (on), tap-mode minimum
  start-to-stop time (0.5 s), hold-mode Space repeat interval (40 ms), tmux
  path, tmux `-L` socket, notification status, restore defaults.

## Permissions

Grant these yourself in **System Settings → Privacy & Security**:

- **Input Monitoring**: for modifier hotkeys (Right ⌥ etc.).
- **Accessibility**: for F-key and かな/英数 hotkeys and the mouse side buttons
  (on by default).
- **Notifications** (optional): banner when the tmux session is missing.

The signature is ad-hoc, so each grant belongs to one build. After every
`./build.sh`, remove the old entry (–) and switch the new one on again.

## Logs

```sh
/usr/bin/log stream --predicate 'subsystem == "local.ClaudeVoiceAnywhere"' --level info
```

## Self-test

```sh
./Tests/run-selftest.sh
```

Runs against a throwaway tmux server on its own socket, never the default one.
Claude Code is played by `Tests/FakeClaude`, a small program that follows the
tap and hold rules above and draws the same footer layout (with decoy
indicator text above the prompt box). The test reproduces the original bug
(stop within 120 ms → recording keeps going), then checks quick taps, rapid
taps, a press right after a stop, an already-running recording, a lost stop,
hold with Enter, a quick hold tap (no stray spaces, no Enter) and auto-submit.
The real event tap, a real Claude Code and real speech are not covered.

## Start at login (optional, not set up)

System Settings → General → **Login Items & Extensions** → *Open at Login* →
**+** → `/Applications/Claude Voice Anywhere.app`.
