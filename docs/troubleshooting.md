# Troubleshooting

First, on Windows: run `brightness -Status` (from `%LOCALAPPDATA%\BrightnessOverlay`) and read
`%LOCALAPPDATA%\BrightnessOverlay\overlay.log`. The log says what the overlay did at start-up, including problems with
hotkeys and your `config.json`.

On Linux/macOS: `brightness-overlay status` and the `overlay.log` in the folder it prints.

- [Windows](#windows)
- [Linux and macOS](#linux-and-macos)
- [It dims, but not the way I expected](#it-dims-but-not-the-way-i-expected)

## Windows

### "Running scripts is disabled on this system"

Windows blocks `.ps1` files by default. Use the `.cmd` files (`Install.cmd`, `Uninstall.cmd`, `brightness.cmd`), which start PowerShell
with the policy bypassed **for that one run only**:

```powershell
powershell -ExecutionPolicy Bypass -File windows\Install.ps1
```

Nothing about your system's policy is changed.

### "Windows protected your PC" (SmartScreen) when I double-click `Install.cmd`

Files downloaded from the internet get a warning. Click **More info → Run anyway**. Or unblock the whole download first:
right-click the ZIP → *Properties* → tick **Unblock** → OK, then extract. The code is short enough to read first: see
[how-it-works.md](how-it-works.md).

### The hotkeys do nothing

1. `brightness -Status`: is the overlay running? If not, `brightness` starts it.
2. Open `overlay.log`. A line like

   ```
   WARN hotkey 'Ctrl+Alt+Up' (brighter) could not be registered - another program may be using it
   ```

   means another program owns that key combination (commonly graphics-driver utilities, which use Ctrl+Alt+Arrows to rotate the
   screen, or another dimming/brightness tool). Pick different keys in `%LOCALAPPDATA%\BrightnessOverlay\config.json`:

   ```json
   { "increaseHotkey": "Ctrl+Alt+PageUp", "decreaseHotkey": "Ctrl+Alt+PageDown" }
   ```

   then run `brightness` to restart. Two copies of this tool also conflict with each other: stop one.
3. Make sure no other copy (for example an older hand-made script) is running: `Get-Process powershell` in PowerShell.

### My antivirus flags `Brightness Overlay.vbs`

Some products dislike `.vbs` launchers. Reinstall with a plain shortcut instead:

```powershell
powershell -ExecutionPolicy Bypass -File windows\Install.ps1 -Launcher shortcut
```

(A console window may flash briefly at login with this option.) If your antivirus objects to the PowerShell script itself:
it uses `Add-Type` (to compile a small window class) and `RegisterHotKey`; both are normal, and the whole file is readable.

### The overlay isn't there after I log in

- Check the launcher exists: `shell:startup` in File Explorer's address bar should contain `Brightness Overlay.vbs` (or `.lnk`).
- Check Task Manager → *Startup apps* hasn't disabled it.
- Run `brightness` manually and read `overlay.log` for an `ERROR` line.

### The screen is still dim after I stopped it

Run `brightness -Stop`. It also removes orphaned overlays. If that somehow fails, end the `powershell.exe` process in Task Manager
(look for the one with the command line containing `BrightnessOverlay.ps1`); the dimming disappears the instant the process ends.

### Two overlays are stacked (screen too dark)

An older copy or a second install is running. `brightness -Status` lists every PID it finds for this folder; `brightness` restarts with exactly one.
A copy from a *different* settings folder (for example an older hand-made script) must be stopped by its own means or in Task Manager.

### Part of my screen isn't dimmed / I plugged in a monitor

The overlay re-fits when Windows reports a display change. If something looks off, run `brightness` to restart it. Set
`"primaryMonitorOnly": true` to leave external monitors alone.

### Something is bright on top of the overlay

By design the overlay can't cover the UAC prompt, the lock/sign-in screen, or exclusive-fullscreen games and some video players.
Switch the game to *borderless windowed* to dim it.

## Linux and macOS

### Linux: "No compositing manager is running"

Opacity is applied by the compositor; without one the overlay would be solid black, so the tool refuses. Enable compositing in your
desktop/window manager, or run a standalone one (`picom`, `xcompmgr`). If you're sure your setup composites, `brightness-overlay start --force`.

### Linux: the screen went completely black

Run `brightness-overlay stop` (use a TTY with Ctrl+Alt+F3 if you can't see). This means the compositor ignores
`_NET_WM_WINDOW_OPACITY`. Please file a Platform report with your desktop and session type. Use `brightness-overlay test` first on a
new setup: it reverts by itself after 5 seconds.

### Linux: the hotkey I bound doesn't work

Desktop shortcut daemons often have a minimal `PATH`. Use the absolute path (`/home/you/.local/bin/brightness-overlay up`). See [linux.md](linux.md).

### Linux on Wayland: nothing happens or it's behind my windows

The overlay is an X11 window, shown through XWayland. Whether it stacks above native Wayland windows depends on the compositor.
Log in with an **Xorg/X11 session** if you can, or see the Wayland notes in [linux.md](linux.md).

### macOS

The macOS port is experimental. If `install.sh` fails to compile, please open an issue with the compiler output.

## It dims, but not the way I expected

- **No battery saving / blacks look grey:** inherent to an overlay: see "What it can't do" in the README.
- **Screenshots are dim:** they capture the screen including the overlay.
- **Brightness steps of 10% feel coarse:** set `"step": 5` (Windows) or `brightness-overlay down 5` (Linux/macOS).
- **I want it brighter than 100%:** an overlay can only dim. Max brightness is whatever your hardware backlight is set to.

Still stuck? [Open an issue](../../../issues/new/choose) and include your OS version, laptop model, the output of `brightness -Status`, and `overlay.log`.
