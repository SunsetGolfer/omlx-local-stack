#!/bin/bash
# Health-check the local inference stack and run a real smoke test.
set -uo pipefail

OMLX="${OMLX_URL:-http://127.0.0.1:8000}"   # keyless relay front door
FREE="${FREELLM_URL:-http://127.0.0.1:31415}"
MODEL="${OMLX_MODEL:-Qwen4-35B-A3B-oQ4e-mtp}"
# Auth key: required when oMLX is bound to a non-loopback host.
KEY="${OMLX_API_KEY:-$(python3 -c "import json;print(json.load(open('$HOME/.omlx/settings.json'))['auth']['api_key'])" 2>/dev/null)}"
rc=0

check() { # name url [auth]
  local name=$1 url=$2 auth=${3:-}
  local out
  if [ -n "$auth" ]; then
    out=$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $auth" "$url")
  else
    out=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$url")
  fi
  if [ "$out" = "200" ]; then
    printf '  %-12s %s  OK\n' "$name" "$out"
  else
    printf '  %-12s %s  FAIL\n' "$name" "$out"; rc=1
  fi
}

echo "endpoints:"
check oMLX "$OMLX/v1/models" "$KEY"
if [ -n "${FREELLM_KEY:-}" ]; then
  check FreeLLMAPI "$FREE/v1/models" "$FREELLM_KEY"
else
  echo "  FreeLLMAPI   skipped (set FREELLM_KEY to check)"
fi

echo
echo "models:"
curl -s -m 10 -H "Authorization: Bearer $KEY" "$OMLX/v1/models" \
  | python3 -c 'import json,sys
d=json.load(sys.stdin).get("data",[])
[print("  %-32s %s ctx=%s" % (m["id"], m.get("model_type","-"), m.get("max_model_len","-"))) for m in d]' \
  2>/dev/null || { echo "  could not parse model list"; rc=1; }

echo
echo "smoke test ($MODEL):"
body=$(curl -s -m 900 "$OMLX/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  ${KEY:+-H "Authorization: Bearer $KEY"} \
  -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: READY\"}],\"max_tokens\":32}")

echo "$body" | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: print("  FAIL: non-JSON response"); sys.exit(1)
if "error" in d:
    print("  FAIL:", d["error"].get("message","?")[:300]); sys.exit(1)
u=d.get("usage",{})
print("  content  :", repr(d["choices"][0]["message"].get("content")))
print("  load     :", u.get("model_load_duration"), "s")
print("  ttft     :", u.get("time_to_first_token"), "s")
print("  gen      :", u.get("generation_tokens_per_second"), "tok/s")
' || rc=1

echo
if [ $rc -eq 0 ]; then echo "RESULT: healthy"; else echo "RESULT: problems (see above)"; fi
exit $rc
