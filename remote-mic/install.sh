#!/bin/bash
# Install siri-remote-mic as two launchd jobs:
#   local.siri-remote-mic      LaunchAgent (you):  the agent binary, built from agent.swift
#                                         and copied to ~/Library/Application Support/siri-remote-mic/.
#                                         Decodes the remote's audio into BlackHole 2ch.
#   local.siri-remote-mic.tap  LaunchDaemon (root): /usr/local/libexec/siri-remote-mic-tap.py,
#                                         a root-owned copy of tap.py that hooks BTLEServer with lldb.
# Needs: Apple Silicon, SIP disabled, BlackHole 2ch, Homebrew opus, Xcode or the Command Line Tools.
# Run as your normal user; it asks for your password once (sudo) for the root part.
#
# Optional environment:
#   BLACKHOLE_UID=...   Core Audio UID of the loopback device (default BlackHole2ch_UID)
#   LIBOPUS=/path/...   libopus.dylib (default: Homebrew under /opt/homebrew or /usr/local)
#   FORCE=1             install even if `csrutil status` does not say "disabled"
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
AGENT=local.siri-remote-mic
DAEMON=local.siri-remote-mic.tap
APP_DIR="$HOME/Library/Application Support/siri-remote-mic"
BIN="$APP_DIR/siri-remote-mic"
TAP=/usr/local/libexec/siri-remote-mic-tap.py
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT.plist"
DAEMON_PLIST=/Library/LaunchDaemons/$DAEMON.plist
BLACKHOLE_UID=${BLACKHOLE_UID:-BlackHole2ch_UID}
LIBOPUS=${LIBOPUS:-}

die() { echo "error: $*" >&2; exit 1; }
[[ $EUID -ne 0 ]] || die "run as your normal user, not with sudo (the script calls sudo itself)"
[[ $(uname -m) == arm64 ]] || die "Apple Silicon only: the BTLEServer hook is arm64e-specific"
if ! csrutil status | grep -q "status: disabled"; then
  [[ ${FORCE:-} == 1 ]] || die "SIP is not disabled ($(csrutil status)). The tap cannot attach to BTLEServer with SIP on. See README, Requirements. Set FORCE=1 to install anyway."
  echo "warning: SIP is not reported as disabled; the tap will probably fail to attach" >&2
fi
if [[ -z $LIBOPUS ]]; then
  for p in /opt/homebrew/lib/libopus.dylib /usr/local/lib/libopus.dylib; do [[ -e $p ]] && LIBOPUS=$p && break; done
fi
[[ -n $LIBOPUS && -e $LIBOPUS ]] || die "libopus not found: brew install opus (or set LIBOPUS=/path/to/libopus.dylib)"
PY=$(xcrun -f python3 2>/dev/null) || die "python3 from Xcode / Command Line Tools not found: xcode-select --install"
"$PY" -c "import sys; sys.path.insert(0, '$(/usr/bin/lldb -P 2>/dev/null)'); import lldb" 2>/dev/null \
  || die "$PY cannot import lldb's Python module (lldb -P). Install Xcode or the Command Line Tools."
if [[ $BLACKHOLE_UID == BlackHole2ch_UID && ! -d /Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver ]]; then
  die "BlackHole 2ch not found in /Library/Audio/Plug-Ins/HAL: brew install blackhole-2ch (then reboot or restart coreaudiod)"
fi

echo "== building the agent"
mkdir -p "$ROOT/build" "$APP_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
swiftc -O "$HERE/agent.swift" -o "$ROOT/build/siri-remote-mic" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$HERE/Info.plist"
codesign -f -s - -i "$AGENT" "$ROOT/build/siri-remote-mic"
# The Microphone grant is tied to the binary's code signature: keep the installed copy when unchanged,
# so a reinstall does not ask again.
cmp -s "$ROOT/build/siri-remote-mic" "$BIN" || install -m 755 "$ROOT/build/siri-remote-mic" "$BIN"

echo "== installing the root tap (sudo)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/$DAEMON.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$DAEMON</string>
<key>ProgramArguments</key><array><string>$PY</string><string>$TAP</string></array>
<key>EnvironmentVariables</key><dict>
  <key>SIRI_REMOTE_MIC_UID</key><string>$(id -u)</string>
</dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ExitTimeOutSecs</key><integer>10</integer>
<key>StandardOutPath</key><string>/Library/Logs/siri-remote-mic-tap.log</string>
<key>StandardErrorPath</key><string>/Library/Logs/siri-remote-mic-tap.log</string>
</dict></plist>
P
# Root runs a root-owned copy of tap.py, never the file in this (user-writable) checkout.
sudo /bin/sh -c "
  launchctl bootout system/$DAEMON 2>/dev/null; sleep 1
  install -d -o root -g wheel -m 755 /usr/local/libexec
  install -o root -g wheel -m 755 '$HERE/tap.py' '$TAP'
  install -o root -g wheel -m 644 '$TMP/$DAEMON.plist' '$DAEMON_PLIST'
  launchctl bootstrap system '$DAEMON_PLIST'"

echo "== installing the agent"
cat > "$AGENT_PLIST" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$AGENT</string>
<key>ProgramArguments</key><array><string>$BIN</string></array>
<key>EnvironmentVariables</key><dict>
  <key>SIRI_REMOTE_MIC_BLACKHOLE_UID</key><string>$BLACKHOLE_UID</string>
  <key>SIRI_REMOTE_MIC_LIBOPUS</key><string>$LIBOPUS</string>
</dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$HOME/Library/Logs/siri-remote-mic.log</string>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/siri-remote-mic.log</string>
</dict></plist>
P
launchctl bootout "gui/$(id -u)/$AGENT" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST"

cat <<M

Installed.
  Logs:   ~/Library/Logs/siri-remote-mic.log   /Library/Logs/siri-remote-mic-tap.log
  Check:  remote-mic/check.sh

Microphone permission: macOS should now ask whether "siri-remote-mic" may use the microphone
(writing to BlackHole counts as microphone access). Click Allow. While that prompt is
unanswered, other apps' audio can hang; see README, "Microphone permission".
M
