#!/bin/bash
# sudo research/capture.sh [seconds]  -- see capture_btle.py (root, SIP off)
[[ $EUID -eq 0 ]] || { echo "run with sudo"; exit 1; }
exec "$(xcrun -f python3)" "$(cd "$(dirname "$0")" && pwd)/capture_btle.py" "$@"
