#!/bin/bash
# Install siri-key (Siri key -> Cmd+D) as a LaunchAgent. No sudo.
# Afterwards allow "siri-key" in System Settings > Privacy & Security > Accessibility.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
LABEL=local.siri-key
APP_DIR="$HOME/Library/Application Support/siri-remote-mic"
BIN="$APP_DIR/siri-key"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$ROOT/build" "$APP_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
swiftc -O "$HERE/siri-key.swift" -o "$ROOT/build/siri-key"
codesign -f -s - -i "$LABEL" "$ROOT/build/siri-key"
# The Accessibility grant is tied to the code signature: keep the installed copy when unchanged.
cmp -s "$ROOT/build/siri-key" "$BIN" || install -m 755 "$ROOT/build/siri-key" "$BIN"
cat > "$PLIST" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>$BIN</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$HOME/Library/Logs/siri-key.log</string>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/siri-key.log</string>
</dict></plist>
P
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$(id -u)" "$PLIST"
cat <<M
Installed. Allow "siri-key" in System Settings > Privacy & Security > Accessibility
(use + and pick $BIN if it is not listed), then:
  launchctl kickstart -k gui/$(id -u)/$LABEL
Log: ~/Library/Logs/siri-key.log
M
