#!/bin/bash
# Start oMLX and wait until it actually answers.
#
# Why this exists: `omlx-cli stop` does not always stop the real server, so a
# plain `serve` can hit EADDRINUSE and silently leave a STALE server (old config)
# answering on :8000. This script refuses to do that.
set -uo pipefail

CLI="${OMLX_CLI:-/Applications/oMLX.app/Contents/MacOS/omlx-cli}"
MODELS="${OMLX_MODELS:-$HOME/.ollama/models/mlx-community}"
HOST="${OMLX_HOST:-127.0.0.1}"
PORT="${OMLX_PORT:-8000}"
LOG="${OMLX_LOG:-/tmp/omlx.log}"
# Auth key — required when bound to a non-loopback host.
KEY="${OMLX_API_KEY:-$(python3 -c "import json;print(json.load(open('$HOME/.omlx/settings.json'))['auth']['api_key'])" 2>/dev/null)}"

port_busy() { lsof -i ":$PORT" -sTCP:LISTEN >/dev/null 2>&1; }

# Probe host: for a wildcard bind, loopback is the right probe target.
probe() { [ "$HOST" = "0.0.0.0" ] && echo 127.0.0.1 || echo "$HOST"; }

api() {
  if [ -n "$KEY" ]; then
    curl -s -H "Authorization: Bearer $KEY" "$@"
  else
    curl -s "$@"
  fi
}

wait_ready() {
  for _ in $(seq 1 60); do
    code=$(api -o /dev/null -w '%{http_code}' "http://$(probe):$PORT/v1/models" 2>/dev/null)
    [ "$code" = "200" ] && return 0
    sleep 1
  done
  return 1
}

if port_busy; then
  # Someone is already serving. Verify it is alive, but say so loudly so you
  # don't debug a stale process by mistake.
  echo "port $PORT already in use — reusing the running server (NOT restarting)." >&2
  if wait_ready; then
    echo "up: $(api "http://$(probe):$PORT/v1/models" \
      | python3 -c 'import json,sys;print(", ".join(m["id"] for m in json.load(sys.stdin)["data"]))')"
    echo "warning: config changes require ./scripts/omlx-down.sh first" >&2
    exit 0
  fi
  echo "port busy but not answering /v1/models. Run ./scripts/omlx-down.sh" >&2
  exit 1
fi

[ -d "$MODELS" ] || { echo "model dir not found: $MODELS" >&2; exit 1; }

echo "starting oMLX (models: $MODELS)"
nohup "$CLI" serve \
  --model-dir "$MODELS" \
  --host "$HOST" --port "$PORT" \
  --memory-guard off \
  >"$LOG" 2>&1 &

if wait_ready; then
  echo "up: $(api "http://$(probe):$PORT/v1/models" \
    | python3 -c 'import json,sys;print(", ".join(m["id"] for m in json.load(sys.stdin)["data"]))')"
else
  echo "failed to become ready; tail of $LOG:" >&2
  tail -30 "$LOG" >&2
  exit 1
fi
