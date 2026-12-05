#!/bin/bash
# Remove the siri-key LaunchAgent and binary.
LABEL=local.siri-key
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/Library/Application Support/siri-remote-mic/siri-key"
rmdir "$HOME/Library/Application Support/siri-remote-mic" 2>/dev/null
echo "Removed. The Accessibility entry stays (remove it in System Settings, or: tccutil reset Accessibility $LABEL)"
