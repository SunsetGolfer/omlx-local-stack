# Architecture

## Port map

| Port | Service | Protocol |
|---|---|---|
| `8000` | oMLX | OpenAI-compatible REST (`/v1/*`) |
| `31415` | FreeLLMAPI | OpenAI-compatible REST (`/v1/*`) |
| `11434` | *(former)* Ollama | **decommissioned** |

Both remaining services speak the OpenAI schema, so any client that supports
`openai-completions` works against either. That is the main advantage over
Ollama, which had its own `/api/*` dialect.

## Data flow

```
                    ┌──────────────────────────┐
   pi / agents ───→ │  FreeLLMAPI  :31415      │ ──→ free cloud models
                    │  router: auto/fusion/…   │     (ovh, etc.)
                    └──────────────────────────┘
                          (default provider)

                    ┌──────────────────────────┐
   pi / agents ───→ │  oMLX  :8000             │
                    │  Qwen4-35B-A3B-oQ4e-mtp  │
                    └───────────┬──────────────┘
                                │ mlx-lm / mlx-vlm
                    ┌───────────┴──────────────┐
                    │ Unified memory (~6.8 GB) │
                    │  15% MoE experts resident│
                    └───────────┬──────────────┘
                                │ mmap on demand
                    ┌───────────┴──────────────┐
                    │ SSD: 7 × safetensors     │
                    │ 34.44 GB                 │
                    └──────────────────────────┘
```

## Why the SSD leg exists

Qwen4-35B-A3B has 35B total / 3B active parameters. A dense 35B model would need
~34 GB resident and could not run here at all. Because routing is sparse, only
the experts selected per token must be in RAM. oMLX memory-maps the remainder
and faults them in — trading throughput for feasibility. This is the difference
between "impossible" and "7 tok/s".

## File locations

| Path | Role |
|---|---|
| `/Applications/oMLX.app/Contents/MacOS/omlx-cli` | CLI entrypoint |
| `/Applications/oMLX.app/Contents/MacOS/omlx-server` | actual server binary |
| `~/.omlx/settings.json` | server, discovery, memory, sampling, auth |
| `~/.omlx/model_settings.json` | per-model flags (**offload, trust_remote_code**) |
| `~/.omlx/stats.json` | token counters (safe to delete) |
| `~/.omlx/usage.sqlite3` | usage history |
| `~/.omlx/logs/` | server logs |
| `~/.pi/agent/models.json` | pi client wiring |
| `~/.ollama/models/mlx-community/` | the model (34 GB) |
| `~/.ollama/models/blobs/` | legacy GGUF, unused (23 GB) |

## Process model — the gotcha

There are **two** oMLX things that can own port 8000:

1. `/Applications/oMLX.app/Contents/MacOS/oMLX` — the GUI app (Electron-ish shell)
2. `omlx-server` / the `python3` process it spawns — the actual HTTP server

`omlx-cli stop` stops (1) and prints `oMLX stopped`, but (2) frequently survives,
still holding the port and still serving the *old* configuration. A subsequent
`serve` then hits `[Errno 48] Address already in use`, exits its bind, and your
`curl` silently talks to the stale server.

This is the single most time-consuming trap in this setup. The scripts in
`scripts/` always verify the port rather than trusting the CLI's exit message.

## Auth model

`~/.omlx/settings.json`:

```json
"auth": {
  "api_key": "sk-omlx-…",
  "skip_api_key_verification": true,
  "allow_unauthenticated_inference": false,
  "sub_keys": []
}
```

`skip_api_key_verification: true` means localhost requests pass without a key.
Fine for a single-user loopback server; set a real key and turn this off if you
ever bind to `0.0.0.0` or a LAN address. Note `server_aliases` already lists the
LAN hostname and `192.168.1.99`, so binding wider is one config change away —
do not do that with verification disabled.

## Decommissioned: Ollama

Removed from `~/.pi/agent/models.json`. Its endpoint (`:11434`) and API dialect
(`/api/tags`, `/api/chat`) are gone. Hollama.app may still try to respawn
`ollama serve`; see TROUBLESHOOTING.md.

## LAN access — what is reachable from another machine

Three services, three different bind configs. Only two were LAN-ready.

| Service | Port | Binds | LAN reachable | Requires auth |
|---|---|---|---|---|
| oMLX | 8000 | `0.0.0.0` (`--host 0.0.0.0`) | yes | **yes**, API key |
| FreeLLMAPI | 31415 | `127.0.0.1` by default, `0.0.0.0` with `lanAccess` | after enabling | yes, bearer key |
| LobeChat (docker) | 3210 | `0.0.0.0` via `-p 3210:3210` | yes | no |

### FreeLLMAPI: the `lanAccess` flag

The app hard-binds loopback unless a menu toggle is set. Config lives at
`~/Library/Application Support/FreeLLMAPI/config.json`:

```json
{ "port": 31415, "lanAccess": true }
```

Or toggle it from the menu bar icon: **"Allow LAN access (0.0.0.0)"** — it writes
the flag and relaunches itself. Verify:

```bash
lsof -nP -i :31415 | grep LISTEN     # want *:31415, not 127.0.0.1:31415
```

### oMLX: LAN always implies an API key

`skip_api_key_verification: true` + non-loopback bind is **refused outright**:

```
Configuration error: API key verification cannot be skipped when binding to a
non-loopback host (0.0.0.0).
```

There is no way to have an unauthenticated LAN endpoint. So every remote client
must send `Authorization: Bearer <auth.api_key>`:

```bash
curl -H "Authorization: Bearer sk-omlx-…" http://<host>:8000/v1/models
```

If you genuinely need keyless remote access, keep oMLX on loopback and put a
header-injecting reverse proxy in front of it:

```nginx
# clients call :8001 with no key; nginx adds it
location / {
  proxy_pass http://127.0.0.1:8000;
  proxy_set_header Authorization "Bearer sk-omlx-…";
}
```

Same trick works for FreeLLMAPI if you'd rather not distribute its key.

### Symptom → cause

"Works on localhost, model missing from another machine" is almost always one of:

1. Service bound to `127.0.0.1` (FreeLLMAPI default) → nothing listening on the
   LAN interface. `lsof -nP -i :PORT` shows `127.0.0.1:PORT` instead of `*:PORT`.
2. Client configured with `localhost` in its base URL → points at itself.
3. Missing/incorrect `Authorization` header → 401, which many UIs render as
   "no models available" rather than an auth error.
4. `PAPERLESS_AI_LLM_ALLOW_INTERNAL_ENDPOINTS` / firewall — rarer; this machine's
   macOS firewall is off, so not the cause here.

## Topology change: keyless relay on :8000

oMLX refuses to disable API-key verification on a non-loopback bind, so any
client that cannot send an `Authorization` header — a browser doing LobeChat's
client-side fetch, a web UI, a script — got 401 and reported "model not
available". Browsers cannot be given a key without editing their localStorage.

So the stack now has three layers instead of two:

```
client (any machine, no key)
        │
        ▼
  0.0.0.0:8000   omlx-relay.py   ← injects Authorization, drops keep-alive
        │
        ▼
127.0.0.1:8001   oMLX           ← loopback only, key verification OFF
        │
        ▼
  Qwen4-35B-A3B-oQ4e-mtp
```

| Layer | Port | Auth | Notes |
|---|---|---|---|
| relay | `0.0.0.0:8000` | none (injects key upstream) | launchd `ai.omlx.relay` |
| oMLX | `127.0.0.1:8001` | verification off (loopback only) | launchd `ai.omlx.server` |
| admin UI | `127.0.0.1:8001/admin` | — | moved off 8000 |

**Every existing client keeps its URL.** Nothing needs reconfiguring: LobeChat's
`OPENAI_PROXY_URL`, Hermes, pi and paperless all still point at
`http://<host>:8000/v1` and now work with or without a key.

### Why not just allow unauthenticated inference?

`allow_unauthenticated_inference: true` exists, but the bind-time check is
independent:

```
Configuration error: API key verification cannot be skipped when binding to a
non-loopback host (0.0.0.0).
```

Loopback-only is the only way to run without keys — hence the relay, which is
the component that actually holds the key.

### Trade-off

Anything that can reach `:8000` on your network can use the model, because the
relay is the only gate and it has none. If that's unwanted:

- `RELAY_BIND=127.0.0.1` → local-only keyless, LAN needs the key against `:8001`
  (but `:8001` is loopback, so expose oMLX directly instead and re-enable auth)
- or delete the relay and go back to `0.0.0.0:8000` + `skip_api_key_verification: false`

The relay is ~120 lines of asyncio in `scripts/omlx-relay.py`; it reads the key
from `~/.omlx/settings.json`, so no secret is stored in the plist.

### Health

```bash
curl -s http://127.0.0.1:8000/v1/models        # via relay, no key
curl -s http://127.0.0.1:8001/v1/models        # direct, loopback, no key
launchctl list | grep omlx                     # both agents
```

### Restart / stop

```bash
launchctl kickstart -k gui/$UID/ai.omlx.server
launchctl kickstart -k gui/$UID/ai.omlx.relay
./scripts/omlx-down.sh                          # unloads both, verifies ports free
```

## Reboot behaviour (verified 2026-12-11)

Everything is `launchd` user agents, so it starts at **login**, not at boot.
Auto-login is enabled for `weichelt`, so in practice a reboot restores the stack
without anyone touching it.

| Component | Supervisor | Survives reboot |
|---|---|---|
| oMLX (`127.0.0.1:8001`) | `ai.omlx.server` — `RunAtLoad` + `KeepAlive` | yes |
| relay (`0.0.0.0:8000`) | `ai.omlx.relay` — `RunAtLoad` + `KeepAlive` | yes |
| Open WebUI (`0.0.0.0:3000`) | `ai.openwebui` — `RunAtLoad` + `KeepAlive` | yes |
| Hermes gateway | `ai.hermes.gateway` | yes |
| FreeLLMAPI (`0.0.0.0:31415`) | **login item** (was missing, added) | yes, since 2026-12-11 |

### Gap found and fixed: FreeLLMAPI was not a login item

Its "Start at login" was off, so after a real reboot `:31415` would have been
dead — the one service not covered by launchd. Fixed with:

```bash
osascript -e 'tell application "System Events" to make login item at end \
  with properties {path:"/Applications/FreeLLMAPI.app", hidden:true}'
```

Verify: `osascript -e 'tell application "System Events" to get the name of every login item'`
→ `Forel, FreeLLMAPI, RustDesk`

### Cold-start test

Rather than trust the plists, all three agents were unloaded, ports confirmed
free, then loaded again:

```
unloaded ai.omlx.relay ai.omlx.server ai.openwebui
ports 8000/8001/3000 -> free
loaded all three -> listening after 15s
first inference -> model loaded in 3.53s, 'READY', 6.8 tok/s
Open WebUI  -> UI 200, login ok, model listed, chat 'POSTBOOT OK'
FreeLLMAPI  -> 200 with key, chat routed
```

oMLX loads the model lazily on the first request, so the very first call after a
reboot costs ~3.5 s on top of normal latency.

### After-reboot checklist

```bash
launchctl list | grep -E "omlx|openwebui|hermes"   # 4 labels, non-zero PID
for p in 8000 8001 3000 31415; do lsof -i :$p -sTCP:LISTEN >/dev/null && echo "$p ok"; done
curl -s http://127.0.0.1:8000/v1/models            # keyless, via relay
./scripts/omlx-verify.sh                           # end-to-end smoke test
```

### Two caveats

1. **IPv4 only.** The relay, Open WebUI and FreeLLMAPI all bind `0.0.0.0`
   (IPv4). A client that resolves the hostname to IPv6 and does not fall back
   will fail. This machine's `m4.fritz.box` resolves to IPv4 only, but an mDNS
   lookup can take a few seconds — a first request may time out while the name
   resolves. Use the IP if that bites.
2. **Login, not boot.** If auto-login is ever disabled, the agents start when the
   user logs in, not when the machine powers on.
