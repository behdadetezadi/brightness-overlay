# Contributing

Thanks for helping! The single most valuable thing you can do is **tell us whether it works on your setup**
(OS, desktop environment, laptop): open a *Platform report* issue. The Linux and macOS ports in particular need real-world results.

## Reporting a problem

Use the *Bug report* issue form. The most useful details: OS and version, laptop/monitor model, how you installed it, the output of
`brightness -Status` (Windows) or `brightness-overlay status` (Linux/macOS), and the `overlay.log` from the settings folder.

## Project layout

```
windows/    BrightnessOverlay.ps1 (the program), Install/Uninstall (.ps1 + .cmd), brightness.cmd, config.example.json
linux/      brightness-overlay.py (the program), install.sh
macos/      brightness-overlay.swift (experimental), install.sh
tests/      Test-Windows.ps1 (end-to-end, interactive), test_linux.py (unittest)
docs/       how-it-works, troubleshooting, linux, macos
```

## Running the tests

**Windows** (interactive: it dims your screen for about a minute, shows small grey squares near the screen edges and sends key presses.
Don't type while it runs; it uses its own settings folder and different hotkeys, so an installed copy is unaffected):

```powershell
powershell -ExecutionPolicy Bypass -File tests\Test-Windows.ps1
```

It prints `PASS`/`FAIL` per check and exits with the number of failures.

**Linux:**

```bash
python3 -m unittest -v tests/test_linux.py
```

Headless tests run anywhere. X11 tests run when `DISPLAY` is set (and briefly map a full-screen window); on a machine without a display use
`xvfb-run -a python3 -m unittest -v tests/test_linux.py`.

**macOS:** `swiftc -O -swift-version 5 macos/brightness-overlay.swift -o /tmp/brightness-overlay` must compile, then try `test` by hand.

## Rules that exist for a reason

- **Windows `.ps1` and `.cmd` files must be ASCII-only.** Windows PowerShell 5.1 reads BOM-less files as ANSI, so an em dash or smart quote silently
  corrupts a script. CI fails on any non-ASCII byte.
- **The embedded C# must be C# 5.** Windows PowerShell 5.1 compiles it with the .NET Framework compiler: no `?.`, `$""`, `out var`, expression-bodied members.
- **`.cmd` files keep CRLF line endings** (`.gitattributes` marks them `-text`). Edit them with an editor that preserves that.
- **Never decide "started OK" from a log you didn't just clear.** A stale `READY` line caused a real bug.
- **Identify a background process by PID *and* start time.** Never kill by PID alone.
- **A change must never be able to leave the screen black.** Keep the 10% floor, and on Linux keep the compositor check.
- Tests that touch the real desktop must use an isolated settings folder (`BRIGHTNESS_OVERLAY_HOME`) so they never disturb a user's installed copy.

## Ideas that would be welcome

- Native Wayland support through `wlr-layer-shell` (sway, Hyprland, KDE) for Linux.
- `--primary-only` on Linux (needs XRandR) and macOS.
- Verification on Windows 11, multi-monitor, mixed-DPI and docked setups; real-world reports for Linux desktops and macOS.
- A tray icon or a small slider UI (keep the zero-install, readable-source spirit).

## Pull requests

Keep changes focused, run the tests for the platform you touched, and describe what you verified and on what system.
If you could only test part of a change (say, you changed the Swift file without a Mac), say so in the PR. That's fine and appreciated.
Add a line to `CHANGELOG.md`.
