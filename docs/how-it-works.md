# How it works

Brightness Overlay is deliberately small. This page explains the mechanism on each platform and, more
usefully, **why it is built the way it is**, so you can trust it, debug it, or port it.

## The idea

Every desktop lets a program put a window on top of everything else. If that window is

1. the size of the screen,
2. black,
3. partly transparent,
4. **click-through** (mouse and keyboard pass to the window underneath), and
5. never given focus,

then the screen looks dimmer and nothing else changes. Brightness is `100% − opacity`. Hotkeys change the opacity.

```
 what you see        =   your desktop        ×   (1 − opacity)
 ┌──────────────┐        ┌──────────────┐        ┌──────────────┐
 │  dimmed      │   =    │  windows,    │   +    │ black overlay│  ← topmost, click-through,
 │  desktop     │        │  apps, video │        │ at N% opacity│    never focused
 └──────────────┘        └──────────────┘        └──────────────┘
```

Because the overlay is "just a window", it needs no driver, no administrator rights and no hardware
support. That is the whole point, and also the source of its limits (see the README).

## Windows

One PowerShell file, [`windows/BrightnessOverlay.ps1`](../windows/BrightnessOverlay.ps1). It embeds a short C# class (compiled
at start-up by PowerShell's `Add-Type`) so there is no `.exe` to download, nothing to build, and every line is readable.

**The window** is a WinForms `Form` with these extended styles:

| Style | Effect |
|---|---|
| `WS_EX_LAYERED` | allows a per-window opacity (`Form.Opacity`) |
| `WS_EX_TRANSPARENT` | **click-through**: mouse events fall to the window below |
| `WS_EX_NOACTIVATE` | never takes keyboard focus; overrides `ShowWithoutActivation` |
| `WS_EX_TOOLWINDOW` | hidden from Alt+Tab and the taskbar |
| `TopMost` | above normal windows; a 2-second timer calls `SetWindowPos(HWND_TOPMOST, SWP_NOACTIVATE)` to climb back above other topmost windows |

**Hotkeys** use `RegisterHotKey`, a system-wide registration that works in every program and needs no
keyboard hook (so it is not keylogger-like, and antivirus rarely minds). If another program already owns the
combination, Windows refuses; the tool logs *which* hotkey failed instead of failing silently.

**Display changes:** the window handles `WM_DISPLAYCHANGE` (monitor plugged in, resolution changed) and re-fits
itself to the virtual screen (or the primary monitor if `primaryMonitorOnly`).

**DPI scaling:** `powershell.exe` is not DPI-aware, so on a 125% display it sees a 1536×864 screen and Windows scales
the overlay up to the real 1920×1080. The tests confirm it covers all four corners.

### Process model

```
brightness.cmd / Install / login launcher
        │
        ▼
BrightnessOverlay.ps1   (launcher)      ──starts──▶   powershell.exe -WindowStyle Hidden ... -Daemon -StateDir "<dir>"
  1. stop any old overlay                                   (the overlay window + hotkeys; runs until stopped)
  2. delete the old log
  3. start the daemon
  4. wait for "READY" in the log, print result
```

Design decisions, each learned from a real failure while building and testing it:

- **The log is deleted before each launch.** The launcher decides "started OK" by waiting for `READY` in the log.
  If the old log were still there, the *previous* run's `READY` was mistaken for the new one, the launcher returned
  immediately, and overlays piled up. (Found by the end-to-end test.)
- **The daemon is identified by PID *and* process start time**, never by PID alone. Windows reuses PIDs, and a stale pid
  file must never make `-Stop` kill an unrelated program.
- **`-Stop` also sweeps for orphans.** Every daemon carries `-StateDir "<folder>"` on its command line, so `-Stop` can find
  and end any overlay belonging to that settings folder even if its pid file is lost. (An earlier hand-made version kept
  its pid file in `%TEMP%`, Windows cleaned it up, and the overlay could no longer be stopped except from Task Manager.)
- **State lives in `%LOCALAPPDATA%\BrightnessOverlay`, not `%TEMP%`**: `level.txt`, `config.json`, `overlay.pid`, `overlay.log`.
- **It always launches Windows PowerShell 5.1** (`powershell.exe`), which ships with every Windows 10/11, never PowerShell 7.
- **A minimum of 10%.** The screen can never be driven fully black, so a stray key press can't leave you blind.
- **Config errors are warnings, never fatal.**
- **The `.ps1` files are ASCII-only.** Windows PowerShell 5.1 reads BOM-less files as ANSI, so a stray "smart quote" would
  silently corrupt a script. CI checks this.

### Why not gamma ramps, WMI or DDC/CI?

Those are the "real" ways to change brightness, and where they work you should prefer them:

- **WMI / ACPI backlight** (`WmiMonitorBrightness`) controls the laptop's backlight. When the display runs on the *Microsoft Basic
  Display Adapter* it reports `Not supported`: there is nothing to talk to.
- **DDC/CI** (what Twinkle Tray uses) controls external monitors that support it. Laptop panels generally don't.
- **Gamma ramps** (`SetDeviceGammaRamp`) depend on the display driver too, and some tools and games reset them.

An overlay depends on none of that, which is why it works when the others don't.

## Linux

[`linux/brightness-overlay.py`](../linux/brightness-overlay.py): Python 3 standard library plus `ctypes` calls into the system's own `libX11` and `libXext`.
No GTK, no Qt, no pip packages.

- **Window:** an X11 *override-redirect* window (the window manager neither decorates nor focuses it) covering the root window,
  filled black. Opacity is the `_NET_WM_WINDOW_OPACITY` property, which compositing managers (Mutter, KWin, Xfwm4,
  Muffin, Marco, picom, xcompmgr…) apply.
- **Click-through:** an empty X SHAPE *input* region (`XShapeCombineRectangles(ShapeInput, 0 rectangles)`).
- **Compositor check:** if no compositing manager owns `_NET_WM_CM_S0`, the window would be **solid black**. So the daemon waits
  briefly (the compositor may start a moment after you at login) and then **refuses to run** with an explanation. `--force` overrides it.
- **Always on top:** unmanaged windows have no "always on top" flag, so the window is re-raised every 2 seconds.
- **Control channel: signals.** `up`/`down`/`set` write the level file and send `SIGHUP`; the daemon wakes at once (a
  `set_wakeup_fd` socket ends its `select`) and re-reads the file. No sockets, no D-Bus.
- Same identity, orphan and fresh-log rules as Windows (PID + `/proc/<pid>/stat` start time).
- **Hotkeys are not built in.** There is no portable global-hotkey API on Linux (X11 grabs, Wayland portals and each desktop's
  shortcut daemon all differ), and every desktop already has a shortcut settings page. So you bind `brightness-overlay up` / `down` there.
  See [linux.md](linux.md).

## macOS

[`macos/brightness-overlay.swift`](../macos/brightness-overlay.swift) (experimental, never run by the author): one `NSWindow` per screen, borderless, `level = .screenSaver`,
`ignoresMouseEvents = true`, collection behaviour `canJoinAllSpaces + stationary + fullScreenAuxiliary`, background `black @ (1 − level)`.
Hotkeys use Carbon's `RegisterEventHotKey` (no Accessibility permission needed). Same CLI and signal protocol as Linux.

## Not covered by any platform

The overlay cannot dim things drawn above it by the system (secure desktops such as the Windows UAC prompt and lock screen,
exclusive-fullscreen games), and it does not save power. See the README's limits table.
