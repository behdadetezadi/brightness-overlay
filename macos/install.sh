#!/usr/bin/env bash
# Build, install and (optionally) auto-start Brightness Overlay on macOS. No sudo needed.
# EXPERIMENTAL: see docs/macos.md.
#
#   ./install.sh                 build, install, start now and at every login
#   ./install.sh --no-autostart  build and start now, but not at login
#   ./install.sh --no-start      build and install only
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
        -h | --help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "This installer is for macOS. For Linux use ../linux/install.sh; for Windows use ../windows/Install.cmd." >&2
    exit 1
fi

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
BIN="$BIN_DIR/brightness-overlay"
STATE_DIR="${BRIGHTNESS_OVERLAY_HOME:-$HOME/Library/Application Support/BrightnessOverlay}"
LABEL="io.github.brightness-overlay"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

if [ "$UNINSTALL" -eq 1 ]; then
    if [ -x "$BIN" ]; then "$BIN" stop || true; fi
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST" "$BIN"
    rm -rf "$STATE_DIR"
    echo "Brightness Overlay removed. Your screen is back to normal."
    exit 0
fi

if ! command -v swiftc >/dev/null 2>&1; then
    echo "swiftc (Swift compiler) not found. Install Apple's command line tools, then run this again:" >&2
    echo "    xcode-select --install" >&2
    exit 1
fi

mkdir -p "$BIN_DIR"
echo "Compiling..."
swiftc -O -swift-version 5 "$SRC_DIR/brightness-overlay.swift" -o "$BIN"
echo "Installed: $BIN"

case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) echo "Note: $BIN_DIR is not on your PATH. Add this line to ~/.zshrc:  export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
esac

if [ "$AUTOSTART" -eq 1 ]; then
    mkdir -p "$HOME/Library/LaunchAgents" "$STATE_DIR"
    cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
        <string>daemon</string>
        <string>--state-dir</string>
        <string>$STATE_DIR</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><false/>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$STATE_DIR/launchd.log</string>
    <key>StandardErrorPath</key><string>$STATE_DIR/launchd.log</string>
</dict>
</plist>
EOF
    echo "Starts at login: $PLIST"
else
    rm -f "$PLIST"
fi

if [ "$START" -eq 1 ]; then
    "$BIN" start || echo "The overlay did not start now (see the message above)." >&2
fi

cat <<EOF

Done. Try it:
  brightness-overlay test        dims for 5 seconds, then puts everything back
  brightness-overlay set 60      60% brightness
  Control+Option+Up / Down       hotkeys while it runs

Uninstall: ./install.sh --uninstall
EOF
