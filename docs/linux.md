# Linux guide

> **Status: partly tested.** The command line, process handling, installer and the overlay window's X11 properties are
> covered by automated tests on Ubuntu 24.04. What has **not** been verified is the actual visible dimming on real
> desktops (GNOME, KDE, Xfce, …). If you try it, please [tell us how it went](../../../issues/new/choose).

## Before you start: is this the right tool?

```bash
ls /sys/class/backlight/        # empty? then the kernel has no backlight device for your panel
brightnessctl info              # if this works, you don't need an overlay
```

Things to try first (real brightness control):

- Kernel parameter `acpi_backlight=native`, `acpi_backlight=vendor` or `acpi_backlight=video` (add to `GRUB_CMDLINE_LINUX_DEFAULT`,
  run `sudo update-grub`, reboot). Which value works depends on the laptop.
- `xrandr --output eDP-1 --brightness 0.6` (X11; `xrandr` lists your output names). This is gamma-based and needs no overlay.
- External monitor: `ddcutil setvcp 10 50` sets brightness to 50 through the monitor's own controls.

If none of those work for you, the overlay is a reasonable last resort.

## Requirements

- Python 3.8 or newer (already on practically every distro).
- `libX11` and `libXext` (always present on an X11 desktop; Debian/Ubuntu package names `libx11-6`, `libxext6`).
- A **running compositing manager**. GNOME (Mutter), KDE (KWin), Xfce (Xfwm4, if compositing is enabled in
  *Window Manager Tweaks*), Cinnamon (Muffin) and MATE (Marco, if compositing is enabled) all have one. For window managers without one, run `picom`
  or `xcompmgr`.

No GTK, Qt or pip packages.

## Install

```bash
bash linux/install.sh
brightness-overlay test          # dims to 50% for 5 seconds, then restores everything
```

The installer puts the program in `~/.local/share/brightness-overlay/`, links it as `~/.local/bin/brightness-overlay`, and (unless
`--no-autostart`) adds `~/.config/autostart/brightness-overlay.desktop` so the last level returns at login. Make sure
`~/.local/bin` is on your `PATH`.

Remove it with `bash linux/install.sh --uninstall`.

## Commands

```
brightness-overlay start [LEVEL]   start (or restart) at LEVEL (10-100) or the last saved level
brightness-overlay set LEVEL       set brightness
brightness-overlay up [N]          brighter by N percent (default 10)
brightness-overlay down [N]        dimmer by N percent (default 10)
brightness-overlay stop            remove the overlay
brightness-overlay status          running? at what level? (exit code 1 if not)
brightness-overlay test            dim to 50% for 5 seconds, then put everything back
```

`up`/`down`/`set` start the overlay automatically if it isn't running. The level is never lower than 10%, so the screen can't go black.
Settings (level, log) live in `~/.local/state/brightness-overlay/`.

## Brightness hotkeys

Linux has no single global-hotkey mechanism, so you bind two shortcuts in your desktop's keyboard settings. **Use the
absolute path**: shortcut daemons often don't have `~/.local/bin` on their `PATH`. Replace `/home/you` with your home folder
(`echo $HOME`).

| Brighter | Dimmer |
|---|---|
| `/home/you/.local/bin/brightness-overlay up` | `/home/you/.local/bin/brightness-overlay down` |

Suggested keys: **Super+F12** / **Super+F11** or **Ctrl+Alt+PageUp** / **PageDown** (many desktops already use Ctrl+Alt+Arrows for workspaces).

- **GNOME:** Settings → Keyboard → *View and Customize Shortcuts* → *Custom Shortcuts* → **+**.
- **KDE Plasma:** System Settings → Keyboard (or *Shortcuts*) → *Add New → Command or Script*.
- **Xfce:** Settings → Keyboard → *Application Shortcuts* → *Add*.
- **Cinnamon / MATE:** Keyboard → Shortcuts → *Custom Shortcuts*.
- **i3 / sway:**

  ```
  bindsym $mod+Prior exec ~/.local/bin/brightness-overlay up
  bindsym $mod+Next  exec ~/.local/bin/brightness-overlay down
  ```
- **No desktop environment:** `xbindkeys` or `sxhkd` work too.

## Wayland

The overlay is an X11 window. In a Wayland session it runs through **XWayland**, and whether it appears above native Wayland
windows depends on the compositor; this has **not** been verified. Your options:

1. Log in with an **Xorg/X11 session** (GNOME: the gear icon on the login screen → *GNOME on Xorg*; KDE: *Plasma (X11)*). This is the supported path.
2. Try it as is: `brightness-overlay test`. If it works on your compositor, please say so in a Platform report.
3. A native Wayland implementation would use the `wlr-layer-shell` protocol (works on sway, Hyprland, KDE; **not** GNOME). It isn't written yet: see
   [CONTRIBUTING.md](../CONTRIBUTING.md) if you'd like to add it.

## How it works

See [how-it-works.md](how-it-works.md#linux). In short: an override-redirect black window with an empty input region, opacity set through `_NET_WM_WINDOW_OPACITY`,
re-raised every two seconds; `up`/`down` write the level file and signal the background process.

## Troubleshooting

See [troubleshooting.md](troubleshooting.md#linux-and-macos). The most common: "No compositing manager is running", and shortcuts that need the absolute path.

## Running the tests

```bash
python3 -m unittest -v tests/test_linux.py             # headless tests; X tests run if DISPLAY is set
xvfb-run -a python3 -m unittest -v tests/test_linux.py # on a machine with no display
```

The X tests briefly map a full-screen window, so on a real desktop the screen dims for a second or two.
