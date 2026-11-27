# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-11-27

First public release, packaged from a personal workaround for a laptop whose Intel GPU was disabled
(leaving the screen without brightness control).

### Added

- **Windows** overlay (`windows/BrightnessOverlay.ps1`): click-through, topmost, never-focused black window with
  global hotkeys (default Ctrl+Alt+Up / Ctrl+Alt+Down), saved level, 10% floor so the screen cannot go black.
- Windows `config.json`: `step`, `increaseHotkey`, `decreaseHotkey`, `primaryMonitorOnly`. Mistakes are warnings, never fatal.
- Windows installer / uninstaller (`Install.cmd`, `Uninstall.cmd`): per-user, no administrator rights, login launcher
  (`.vbs`, or `.lnk` with `-Launcher shortcut`), `brightness.cmd` command-line shortcut.
- `-Status` and `-Stop` (which also removes orphaned overlays), an `overlay.log`, and clear messages when a hotkey is already taken.
- Re-fits automatically when monitors are connected or the resolution changes.
- **Linux (X11)** port (`linux/brightness-overlay.py`): zero dependencies (ctypes + libX11/libXext), compositor safety check,
  `test` command that reverts itself, installer with autostart. Hotkeys are bound in the desktop's shortcut settings.
- **macOS** port (`macos/brightness-overlay.swift`): experimental, untested.
- Documentation: README, how it works, troubleshooting, Linux and macOS guides.
- Tests: 71 Windows end-to-end checks (`tests/Test-Windows.ps1`), Linux unit/integration tests (`tests/test_linux.py`), CI.

### Fixed (compared with the original hand-made script)

- The pid file lived in `%TEMP%`, which Windows can clean up, leaving an overlay that could no longer be stopped. State now lives
  in `%LOCALAPPDATA%\BrightnessOverlay`, daemons are identified by PID **and** start time, and `-Stop` sweeps for orphans.
- Restarting too quickly could leave several overlays stacked (a stale log made the launcher report success early).
- A hotkey that Windows refused to register failed silently; it is now reported.
- The overlay did not follow monitors being plugged in or resolution changes.
