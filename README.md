<img src="docs/icon.png" width="128" alt="App icon: a white microphone with sound waves">

# Claude Voice Anywhere

Push-to-talk for [Claude Code](https://claude.com/claude-code) from any app on
your Mac.

Claude Code can take dictation, but only while its terminal is in front. This
small menu-bar app sends the dictation keys to a Claude Code session running in
tmux, so you can hold a key (or two mouse buttons), speak, and release without
leaving what you are doing.

This is a personal project. It is not affiliated with Anthropic.

## Features

- Works from any app, with a keyboard key or both side buttons of the mouse.
- Follows Claude Code's own voice mode: `/voice tap` or `/voice hold`.
- In hold mode, presses Enter for you once the transcript is in the prompt.
- Start and stop sounds, and a menu-bar icon that turns red while recording.
- No network access and no third-party packages. Recording and transcription
  are done by Claude Code.

## Requirements

- macOS 14 or later
- Xcode or the Command Line Tools (for `swiftc`)
- [tmux](https://github.com/tmux/tmux), for example `brew install tmux`
- Claude Code running inside a tmux session, with voice dictation turned on

## Install

```sh
git clone https://github.com/JeEonPark/claude-voice-anywhere.git
cd claude-voice-anywhere
./build.sh
```

This builds the app, installs it to `/Applications` and starts it.
`./build.sh --no-install` only builds.

Then:

1. **Grant the permission.** In System Settings → Privacy & Security →
   **Accessibility**, turn on *Claude Voice Anywhere*.
2. **Turn on voice in Claude Code.** Type `/voice hold` or `/voice tap`.
3. **Pick the session.** Click the menu-bar icon → **Settings…** → **Target**
   and choose the tmux session Claude Code runs in. The default is
   `mykanban-secretary`, so you will need to change it.

The **Readiness** list at the top of Settings shows what is still missing.

## Use

Hold **Right ⌥ Option**, or both side buttons of the mouse, and speak. Release
to send.

| Claude Code mode | What happens on release |
| --- | --- |
| `/voice hold` | The transcript goes into the prompt, then the app presses Enter. |
| `/voice tap` | Claude Code stops recording and sends the transcript. |

One side button alone still does back / forward.

| Menu-bar icon | Meaning |
| --- | --- |
| Outline microphone | Ready |
| Red microphone | Recording |
| Crossed-out microphone | A permission is missing |
| Warning triangle | Something went wrong; the menu says what |

## Settings

Menu-bar icon → **Settings…**. Changes apply right away.

| Setting | Default | |
| --- | --- | --- |
| Hotkey | Right ⌥ | One modifier key, F1–F20, かな or 英数 |
| Mouse side buttons | On | Hold both to talk |
| Minimum hold | 0.3 s | Shorter presses are ignored; 0 starts at once |
| Target | `mykanban-secretary` | A tmux session, or `session:window.pane` |
| Sounds | On | Start and stop sound, volume |
| Advanced | | Timing, tmux path and socket |

## Permissions

- **Accessibility** is needed for the mouse buttons, F-keys and かな/英数.
- **Input Monitoring** is enough if you turn the mouse buttons off and use a
  modifier key.
- **Notifications** are optional. They tell you when the tmux session is
  missing.

The app is signed ad hoc, so macOS ties a permission to one build. **After every
rebuild**, remove the app from the list with **–** and add it again.

## Troubleshooting

- **Nothing happens.** Check **Readiness** in Settings. If the permission looks
  granted but the app says it is not, remove it and add it again.
- **The mouse buttons do nothing.** Some mice send keystrokes for their side
  buttons. Set the buttons back to normal back / forward in the mouse's own
  software.
- **It records but does not send.** The app reads Claude Code's screen to know
  when the transcript is ready. A new Claude Code version may have changed the
  text it looks for; see [How it works](docs/HOW-IT-WORKS.md).

The log shows what the app saw and sent. It never contains your prompt text:

```sh
/usr/bin/log stream --predicate 'subsystem == "local.ClaudeVoiceAnywhere"' --level info
```

## Start at login

System Settings → General → **Login Items & Extensions** → **+** → choose
*Claude Voice Anywhere*.

## Development

```sh
./Tests/run-selftest.sh
```

The tests use their own tmux server and a stand-in for Claude Code, so they
never touch your sessions or the microphone. See
[How it works](docs/HOW-IT-WORKS.md) for the timing rules behind the code.
