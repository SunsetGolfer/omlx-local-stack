#!/bin/bash
# Start the oMLX stack: oMLX on 127.0.0.1:8001 (keyless) + keyless relay on :8000.
#
# Why two ports: oMLX refuses `skip_api_key_verification` on a non-loopback bind,
# so LAN/browser clients that cannot send an API key got 401. The relay keeps
# oMLX on loopback (no key needed) and injects the key for anything that talks
# to :8000. Clients keep using :8000 and need no key.
set -uo pipefail

CLI="${OMLX_CLI:-/Applications/oMLX.app/Contents/MacOS/omlx-cli}"
MODELS="${OMLX_MODELS:-$HOME/.ollama/models/mlx-community}"
UP_PORT="${OMLX_UPSTREAM_PORT:-8001}"
PORT="${OMLX_PORT:-8000}"
RELAY_BIND="${RELAY_BIND:-0.0.0.0}"
RELAY="$HOME/.omlx/bin/omlx-relay.py"
LOG="${OMLX_LOG:-/tmp/omlx.log}"
RLOG="${OMLX_RELAY_LOG:-/tmp/omlx-relay.log}"

busy() { lsof -i ":$1" -sTCP:LISTEN >/dev/null 2>&1; }

# Prefer launchd if installed — it already knows how to supervise both.
if launchctl list 2>/dev/null | grep -q ai.omlx.server; then
  echo "launchd agents present; use: launchctl kickstart -k gui/$UID/ai.omlx.server"
  echo "                             launchctl kickstart -k gui/$UID/ai.omlx.relay"
fi

if busy "$UP_PORT"; then
  echo "oMLX already on :$UP_PORT"
else
  [ -d "$MODELS" ] || { echo "model dir not found: $MODELS" >&2; exit 1; }
  echo "starting oMLX on 127.0.0.1:$UP_PORT"
  nohup "$CLI" serve --model-dir "$MODELS" --host 127.0.0.1 --port "$UP_PORT" \
    --memory-guard off >"$LOG" 2>&1 &
fi

for _ in $(seq 1 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$UP_PORT/v1/models" 2>/dev/null)" = "200" ] && break
  sleep 1
done

if busy "$PORT"; then
  echo "relay already on :$PORT"
else
  [ -f "$RELAY" ] || { cp "$(dirname "$0")/omlx-relay.py" "$RELAY"; }
  echo "starting relay $RELAY_BIND:$PORT -> 127.0.0.1:$UP_PORT"
  RELAY_BIND="$RELAY_BIND" RELAY_PORT="$PORT" UPSTREAM_PORT="$UP_PORT" \
    nohup /usr/bin/python3 "$RELAY" >"$RLOG" 2>&1 &
  sleep 2
fi

ok=$([ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/v1/models")" = "200" ] && echo yes || echo no)
echo "keyless on :$PORT (models reachable: $ok)"
[ "$ok" = yes ] || { echo "relay log:"; tail -5 "$RLOG" >&2; exit 1; }
