#!/usr/bin/env bash
# Install (or remove) Brightness Overlay for the current user. No root needed.
#
#   ./install.sh                 install, start now, and start at every login
#   ./install.sh --no-autostart  install and start now, but not at login
#   ./install.sh --no-start      install only
#   ./install.sh --uninstall     stop it and remove everything this script installed
set -euo pipefail

AUTOSTART=1
START=1
UNINSTALL=0
for arg in "$@"; do
    case "$arg" in
        --no-autostart) AUTOSTART=0 ;;
        --no-start) START=0 ;;
        --uninstall) UNINSTALL=1 ;;
        -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
INSTALL_DIR="$DATA_HOME/brightness-overlay"
BIN_DIR="$HOME/.local/bin"
LINK="$BIN_DIR/brightness-overlay"
DESKTOP_FILE="$CONFIG_HOME/autostart/brightness-overlay.desktop"
STATE_DIR="${BRIGHTNESS_OVERLAY_HOME:-$STATE_HOME/brightness-overlay}"

if [ "$UNINSTALL" -eq 1 ]; then
    if [ -x "$INSTALL_DIR/brightness-overlay.py" ]; then
        "$INSTALL_DIR/brightness-overlay.py" stop || true
    fi
    rm -f "$DESKTOP_FILE"
    # Only remove the command if it is our symlink.
    if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$INSTALL_DIR/brightness-overlay.py" ]; then
        rm -f "$LINK"
    fi
    rm -rf "$INSTALL_DIR"
    rm -rf "$STATE_DIR"
    echo "Brightness Overlay removed. Your screen is back to normal."
    exit 0
fi

# --- checks ------------------------------------------------------------------
if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 is required. Install it with your package manager (for example: sudo apt install python3)." >&2
    exit 1
fi
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)'; then
    echo "Python 3.8 or newer is required (found $(python3 --version 2>&1))." >&2
    exit 1
fi
if ! python3 -c 'import ctypes; ctypes.CDLL("libX11.so.6"); ctypes.CDLL("libXext.so.6")' 2>/dev/null; then
    echo "Warning: libX11 / libXext could not be loaded. The overlay needs an X11 desktop (or XWayland)." >&2
    echo "         Debian/Ubuntu: sudo apt install libx11-6 libxext6" >&2
fi
if [ "${XDG_SESSION_TYPE:-}" = "wayland" ]; then
    echo "Note: you are on a Wayland session. The overlay runs through XWayland there, which works on some"
    echo "      desktops and not others. If the screen does not dim, see docs/linux.md (Wayland section)."
fi

# --- install -----------------------------------------------------------------
mkdir -p "$INSTALL_DIR" "$BIN_DIR"
install -m 0755 "$SRC_DIR/brightness-overlay.py" "$INSTALL_DIR/brightness-overlay.py"
ln -sf "$INSTALL_DIR/brightness-overlay.py" "$LINK"
echo "Installed: $LINK"

case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) echo "Note: $BIN_DIR is not on your PATH. Add it (for example in ~/.profile) to run 'brightness-overlay' from anywhere." ;;
esac

if [ "$AUTOSTART" -eq 1 ]; then
    mkdir -p "$(dirname "$DESKTOP_FILE")"
    cat >"$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=Brightness Overlay
Comment=Software screen brightness (restores the last level at login)
Exec="$LINK" start
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    echo "Starts at login: $DESKTOP_FILE"
else
    rm -f "$DESKTOP_FILE"
fi

if [ "$START" -eq 1 ]; then
    "$LINK" start || echo "The overlay did not start now (see the message above); it will retry at next login." >&2
fi

cat <<EOF

Done. Try it:
  brightness-overlay test        dims for 5 seconds, then puts everything back
  brightness-overlay set 60      60% brightness
  brightness-overlay up / down   10% steps

Bind 'brightness-overlay up' and 'brightness-overlay down' to keys in your desktop's keyboard
settings to get brightness hotkeys (see docs/linux.md). Uninstall: ./install.sh --uninstall
EOF
