#!/bin/bash
# Read-only health check (e.g. after a reboot or a macOS update).
AGENT=local.siri-remote-mic
DAEMON=local.siri-remote-mic.tap
echo "== SIP";        csrutil status
echo "== launchd"
launchctl print "gui/$(id -u)/$AGENT" 2>/dev/null | grep -E "^\s*(state|pid|last exit code) " || echo "$AGENT: not loaded"
launchctl print "system/$DAEMON" 2>/dev/null | grep -E "^\s*(state|pid|last exit code) " || echo "$DAEMON: not loaded"
echo "== BTLEServer"; pgrep -lx BTLEServer || echo "not running"
echo "== socket";     ls -l /var/tmp/siri-remote-mic.sock 2>/dev/null || echo "missing (agent not running?)"
echo "== tap log";    tail -n 6 /Library/Logs/siri-remote-mic-tap.log 2>/dev/null || echo "no log"
echo "== agent log";  tail -n 8 "$HOME/Library/Logs/siri-remote-mic.log" 2>/dev/null || echo "no log"
