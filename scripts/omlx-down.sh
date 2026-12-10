#!/bin/bash
# Stop oMLX COMPLETELY.
#
# `omlx-cli stop` prints "oMLX stopped" while omlx-server / the python3 process
# keeps holding the port. This kills everything and verifies the port is free.
set -uo pipefail

CLI="${OMLX_CLI:-/Applications/oMLX.app/Contents/MacOS/omlx-cli}"
PORT="${OMLX_PORT:-8000}"

port_busy() { lsof -i ":$PORT" -sTCP:LISTEN >/dev/null 2>&1; }

"$CLI" stop >/dev/null 2>&1 || true

for _ in $(seq 1 5); do
  port_busy || break
  sleep 1
done

if port_busy; then
  echo "port $PORT still held after CLI stop — forcing" >&2
  pkill -9 -f 'omlx-server' 2>/dev/null || true
  pkill -9 -f 'omlx-cli'    2>/dev/null || true
  pkill -9 -f 'oMLX.app'    2>/dev/null || true
  # last resort: whatever still owns the socket
  pids=$(lsof -ti ":$PORT" -sTCP:LISTEN 2>/dev/null)
  [ -n "$pids" ] && kill -9 $pids 2>/dev/null
  sleep 2
fi

if port_busy; then
  echo "ERROR: port $PORT is STILL in use:" >&2
  lsof -i ":$PORT" -sTCP:LISTEN >&2
  exit 1
fi

echo "oMLX stopped, port $PORT free"
