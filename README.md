# Brightness Overlay

**Software brightness control for screens whose backlight can't be controlled.**
A click-through dimming overlay with global hotkeys, for Windows, Linux and macOS.

![License: MIT](https://img.shields.io/badge/license-MIT-blue)
![Windows: tested](https://img.shields.io/badge/Windows-tested-brightgreen)
![Linux: X11](https://img.shields.io/badge/Linux-X11%20(partly%20tested)-yellow)
![macOS: experimental](https://img.shields.io/badge/macOS-experimental-orange)

If your laptop's brightness keys do nothing, the Windows brightness slider is missing, or
`/sys/class/backlight` is empty, this gives you a way to dim the screen anyway: a black,
see-through, click-through window covers the display, and a hotkey makes it more or less opaque.

> **Read this first: it is a workaround, not a fix.** An overlay dims what you *see*; it does not
> lower the backlight. See [What it can't do](#what-it-cant-do) and
> [Try the real fix first](#try-the-real-fix-first).

## Why this exists

On many laptops with two graphics chips (for example Intel + NVIDIA), the screen panel is wired to
the **Intel** chip, and brightness control lives in *its* driver. If that chip is disabled or its
driver is broken, Windows falls back to the *Microsoft Basic Display Adapter*, and the brightness
slider and Fn keys stop working. This tool was built for exactly that situation: an Intel GPU that was
broken and had to stay disabled, leaving the screen stuck at full brightness.

The same symptom shows up with some external monitors (no DDC/CI), unsupported hardware, and
broken ACPI backlight drivers on Linux.

## Do you need this? (30-second check)

| System | Run | You need this tool if… |
|---|---|---|
| **Windows** (PowerShell) | `Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness` | it prints **`Not supported`** or an error. If it prints `CurrentBrightness`, Windows *can* control your backlight and you should fix the slider instead. |
| **Linux** | `ls /sys/class/backlight/` | the folder is **empty** (and `brightnessctl` finds nothing). |
| **macOS** | – | an external display's brightness keys do nothing and [MonitorControl](https://github.com/MonitorControl/MonitorControl) can't help. |

## Try the real fix first

An overlay is the last resort. Before using it, check whether the proper control can be restored:

- **Windows:** Device Manager → *Display adapters*: is the integrated GPU disabled or showing a warning?
  Re-enable it / update or reinstall its driver. Device Manager → *Monitors*: enable *Generic PnP Monitor*.
  Check the BIOS/UEFI graphics mode. For external monitors, try [Twinkle Tray](https://github.com/xanderfrangos/twinkle-tray) (uses the monitor's own brightness control).
- **Linux:** try the kernel parameters `acpi_backlight=native`, `acpi_backlight=vendor` or
  `acpi_backlight=video`; try `brightnessctl`; on X11 `xrandr --output <name> --brightness 0.6`
  (gamma-based, no overlay needed); for external monitors `ddcutil setvcp 10 50`.
- **macOS:** [MonitorControl](https://github.com/MonitorControl/MonitorControl) for external displays.

## Install

| | Windows 10/11 | Linux (X11) | macOS |
|---|---|---|---|
| **Status** | ✅ tested | 🟡 partly tested | 🧪 experimental |
| **Needs** | nothing (built in) | Python 3.8+, a compositor | Xcode command line tools |
| **Install** | double-click `windows\Install.cmd` | `bash linux/install.sh` | `bash macos/install.sh` |

### Windows

1. Download this repository: **Code → Download ZIP** on GitHub, then extract it.
2. Open the `windows` folder and double-click **`Install.cmd`**.
   - If Windows shows *"Windows protected your PC"*, click **More info → Run anyway**. The scripts are
     short and readable: [`BrightnessOverlay.ps1`](windows/BrightnessOverlay.ps1) is the whole program.
3. That's it. The overlay starts now and again at every login.

Use **Ctrl+Alt+↑** for brighter and **Ctrl+Alt+↓** for dimmer (10% steps). No administrator rights are needed.

Prefer the command line? From the extracted folder:

```powershell
powershell -ExecutionPolicy Bypass -File windows\Install.ps1
```

> Windows blocks `.ps1` scripts by default; `Install.cmd` and the command above bypass that **for this one
> run only** and change no system setting.

The installer also puts a short command, `brightness`, in `%LOCALAPPDATA%\BrightnessOverlay` (paste that path into File Explorer's
address bar to open it). Run it from a terminal in that folder, or add the folder to your `PATH` to use it anywhere
(in PowerShell, prefix it with `.\` when running from inside the folder):

| Command | What it does |
|---|---|
| `brightness 60` | set 60% |
| `brightness` | (re)start at the last saved level |
| `brightness -Status` | is it running? at what level? (exit code 1 if not) |
| `brightness -Stop` | remove the overlay (screen back to normal) |

**Uninstall:** double-click `windows\Uninstall.cmd` (a copy also lives in `%LOCALAPPDATA%\BrightnessOverlay`).
It stops the overlay, removes the login launcher and deletes everything it installed.

### Linux

```bash
bash linux/install.sh          # then:  brightness-overlay test
```

Requires Python 3.8+, `libX11`/`libXext` (already on every X11 desktop) and a running **compositing manager**
(GNOME, KDE, Xfce, Cinnamon and MATE all have one). Nothing else to install. Brightness hotkeys are bound in your desktop's
keyboard settings: see **[docs/linux.md](docs/linux.md)** (includes Wayland notes).

### macOS (experimental)

```bash
xcode-select --install          # once, if you don't have the compiler
bash macos/install.sh           # then:  brightness-overlay test
```

Hotkeys: **Control+Option+↑ / ↓**. This port was written without access to a Mac and has never been run;
see **[docs/macos.md](docs/macos.md)**.

## Configuration (Windows)

Optional. Copy `config.example.json` to `config.json` in `%LOCALAPPDATA%\BrightnessOverlay`, edit it, then run `brightness`.

```json
{
  "step": 10,
  "increaseHotkey": "Ctrl+Alt+Up",
  "decreaseHotkey": "Ctrl+Alt+Down",
  "primaryMonitorOnly": false
}
```

| Setting | Meaning | Default |
|---|---|---|
| `step` | percent per key press, 1–50 | `10` |
| `increaseHotkey` / `decreaseHotkey` | modifiers `Ctrl`, `Alt`, `Shift`, `Win` plus one key named as in [`System.Windows.Forms.Keys`](https://learn.microsoft.com/dotnet/api/system.windows.forms.keys) (`Up`, `PageDown`, `F11`, `D1`…) | `Ctrl+Alt+Up` / `Ctrl+Alt+Down` |
| `primaryMonitorOnly` | dim only the main monitor, not external ones | `false` |

A mistake in `config.json` never stops the overlay: the bad setting is ignored and reported (printed by
`brightness`, and written to `%LOCALAPPDATA%\BrightnessOverlay\overlay.log`). If a hotkey is already used by another
program, you are told which one.

Linux and macOS use the same 10% step; on Linux you bind keys yourself, so you choose them.

## What it can't do

Being honest about the limits will save you a bad surprise:

| Limit | Why |
|---|---|
| **No battery saving, no real backlight reduction.** | The backlight stays at whatever the hardware is set to. The overlay only darkens the picture on top. |
| **Blacks stay as bright as the backlight.** At low levels the screen looks greyer and flatter. | Dimming happens after the backlight; it can't switch the backlight off. |
| **It can only dim, never go brighter** than the screen's current maximum. | It's a darkening layer. |
| **Some things draw above it** (Windows): the UAC "Allow this app?" prompt, the lock and sign-in screens, and some exclusive-fullscreen games or video. | Those use a separate secure/fullscreen surface. |
| **Screenshots and whole-screen recordings are darker.** | They capture what's on the screen, overlay included. |
| **It dims every monitor** by default. | Set `primaryMonitorOnly` (Windows) if you dock to an external screen. |
| **Linux needs a compositor**, and **Wayland is best-effort.** | Opacity is applied by the compositor. Without one the window would be solid black, so the tool refuses to start. |

If the overlay process stops (or you run `-Stop`), the screen is instantly back to normal. Nothing is
changed in the display driver or system settings.

## How it works (in one paragraph)

A borderless, topmost, **click-through**, never-focused window the size of the screen is filled with black, and its
opacity is set to `100% − brightness`. Hotkeys are registered with the operating system, so they work in every
application. Your level is saved, and the overlay re-fits itself when monitors are plugged in or the resolution changes.
Details, and the design decisions behind it, are in **[docs/how-it-works.md](docs/how-it-works.md)**.

## Troubleshooting

Hotkeys do nothing? Overlay won't start? Antivirus complaining? → **[docs/troubleshooting.md](docs/troubleshooting.md)**.
Quick check on Windows: `brightness -Status`, and read `%LOCALAPPDATA%\BrightnessOverlay\overlay.log`.

## Platform support and test status

| Platform | Status | What has actually been verified |
|---|---|---|
| **Windows 10** (22H2, PowerShell 5.1, 125% display scaling) | ✅ tested | 71 automated end-to-end checks (`tests/Test-Windows.ps1`): window flags, covers the whole screen, measured on-screen pixel brightness at 70/40/10%, real hotkey presses, limits, persistence, restart, stop, orphan clean-up, bad config, hotkey conflicts, installer, the login launcher started the way Windows does it, uninstaller. |
| **Windows 11** | 🟡 expected to work | Same Windows APIs; not yet run on 11. |
| Multiple monitors, mixed DPI, docking | 🟡 not verified | Code handles display changes; only a single-monitor machine was available. |
| **Linux, X11** | 🟡 partly tested | 17 automated tests on Ubuntu 24.04 (WSL2): command line, signals, orphan/stale-PID handling, rapid key presses, the real X11 window's properties (override-redirect, full-screen, opacity, click-through input region), plus a manual run of the installer. **Not verified:** the visible dimming under real compositors (GNOME, KDE, Xfce…), and the autostart entry on a real desktop. |
| Linux, Wayland | 🟡 best-effort | Runs through XWayland; may or may not stack above native windows. Not verified. |
| **macOS** | 🧪 experimental | Never compiled or run by the author. CI compiles it; real-hardware reports wanted. |

**Got a different setup? Please [open a "Platform report" issue](../../issues/new/choose)** to tell us whether it works.
That is the most useful contribution anyone can make to this project.

## Related projects

[Twinkle Tray](https://github.com/xanderfrangos/twinkle-tray) (Windows, real monitor brightness),
[MonitorControl](https://github.com/MonitorControl/MonitorControl) (macOS),
[`brightnessctl`](https://github.com/Hummer12007/brightnessctl) and [`ddcutil`](https://www.ddcutil.com/) (Linux).
Use those when your hardware supports them; use this when it doesn't.

## Contributing

Bug reports, platform reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
