#!/bin/bash
# Remove both launchd jobs and the installed files. Asks for your password once (sudo).
# Stopping the tap removes its breakpoint and detaches from BTLEServer; stopping the agent
# puts the default input back if it was BlackHole.
AGENT=local.siri-remote-mic
DAEMON=local.siri-remote-mic.tap
[[ $EUID -ne 0 ]] || { echo "run as your normal user, not with sudo" >&2; exit 1; }
sudo /bin/sh -c "
  launchctl bootout system/$DAEMON 2>/dev/null
  rm -f /Library/LaunchDaemons/$DAEMON.plist /usr/local/libexec/siri-remote-mic-tap.py"
launchctl bootout "gui/$(id -u)/$AGENT" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$AGENT.plist" /var/tmp/siri-remote-mic.sock
rm -f "$HOME/Library/Application Support/siri-remote-mic/siri-remote-mic"
rmdir "$HOME/Library/Application Support/siri-remote-mic" 2>/dev/null
cat <<M
Removed. Left in place:
  logs: ~/Library/Logs/siri-remote-mic.log, /Library/Logs/siri-remote-mic-tap.log
  the Microphone permission entry (remove with: tccutil reset Microphone $AGENT)
  BlackHole, opus, and your SIP setting
M
