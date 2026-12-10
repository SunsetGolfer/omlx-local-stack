#!/bin/bash
# Stop the whole stack: launchd agents first, then any stragglers.
set -uo pipefail
CLI="${OMLX_CLI:-/Applications/oMLX.app/Contents/MacOS/omlx-cli}"

for label in ai.omlx.relay ai.omlx.server; do
  plist="$HOME/Library/LaunchAgents/$label.plist"
  [ -f "$plist" ] && launchctl unload "$plist" 2>/dev/null && echo "unloaded $label"
done

"$CLI" stop >/dev/null 2>&1 || true
pkill -f omlx-relay.py 2>/dev/null || true
pkill -9 -f 'omlx-server' 2>/dev/null || true
pkill -9 -f 'oMLX.app' 2>/dev/null || true
sleep 2

rc=0
for p in 8000 8001; do
  if lsof -i ":$p" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port $p STILL in use:" >&2; lsof -i ":$p" -sTCP:LISTEN >&2; rc=1
  else
    echo "port $p free"
  fi
done
exit $rc
