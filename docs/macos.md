# macOS guide

> **Status: experimental and untested.** The macOS port was written without access to a Mac and has **never been compiled or
> run by its author**. It uses well-established AppKit and Carbon APIs and is checked by a CI job that compiles it on a macOS runner,
> but real-hardware reports are what will make it trustworthy. If you try it, please
> [tell us what happened](../../../issues/new/choose), whether it worked or not.

## Do you need this?

Apple's own displays and Apple Silicon Macs have working brightness control. This is for the rare cases without it:
an external monitor that ignores the brightness keys, unsupported hardware, a Hackintosh. Try these first:

- [MonitorControl](https://github.com/MonitorControl/MonitorControl) controls external displays through DDC and can also dim in software.
- System Settings → Displays: is there a brightness slider for that screen?

## Install

You need Apple's command line tools (they include the Swift compiler):

```bash
xcode-select --install        # once; a dialog opens
bash macos/install.sh
brightness-overlay test       # dims to 50% for 5 seconds, then restores everything
```

`install.sh` compiles `brightness-overlay.swift` to `~/.local/bin/brightness-overlay` and, unless you pass `--no-autostart`, installs a
LaunchAgent (`~/Library/LaunchAgents/io.github.brightness-overlay.plist`) so the overlay starts at login.
Add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` if the command isn't found. Remove everything with `bash macos/install.sh --uninstall`.

Compiling it yourself: `swiftc -O -swift-version 5 macos/brightness-overlay.swift -o brightness-overlay`. (It must be a compiled program, not run
with `swift file.swift`, because it starts a copy of itself in the background.)

## Use

Hotkeys while it runs: **Control+Option+↑** (brighter) and **Control+Option+↓** (dimmer), 10% steps. No Accessibility or
Screen Recording permission is needed.

```
brightness-overlay start [LEVEL]   start (or restart)
brightness-overlay set LEVEL       10-100
brightness-overlay up [N] / down [N]
brightness-overlay stop
brightness-overlay status
brightness-overlay test            dim to 50% for 5 seconds, then restore
```

Settings and the log are in `~/Library/Application Support/BrightnessOverlay/`.

## Known unknowns

These are the things nobody has checked yet. Reports on any of them are valuable:

- Does it appear above full-screen apps and in every Space? (It is configured to.)
- Behaviour with several displays, and when displays are connected or removed (it rebuilds its windows on the screen-change notification).
- Whether `Control+Option+↑/↓` conflicts with anything on current macOS versions.
- Notarisation/Gatekeeper: a locally compiled binary shouldn't be quarantined, but that is untested.

## How it works

See [how-it-works.md](how-it-works.md#macos).
