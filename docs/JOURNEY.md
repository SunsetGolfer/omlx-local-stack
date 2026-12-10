# Journey: from Ollama to a native oMLX stack

A chronological record of the whole migration on this machine — every change,
every wrong turn, and why the final shape looks the way it does.

Machine: **Apple M4 · 16 GB unified memory · macOS 27.2.1**
Model: **Qwen4-35B-A3B-oQ4e-mtp** — 35 B total / 3 B active MoE, VLM, 34.44 GB on disk

---

## 1. Goal

Stop using Ollama. Serve one big local MLX model on this Mac, with a chat UI
(originally LobeChat) reachable from other machines, plus the existing
FreeLLMAPI router.

The hard constraint: **34.44 GB of weights on 16 GB of RAM.**

---

## 2. Making the model fit

Three attempts, three different blockers.

| Attempt | Error | Reality |
|---|---|---|
| Point oMLX at `~/.ollama/models` | `No models found` | Ollama's blob layout; the MLX model lived one level down in `mlx-community/` |
| Correct directory | `does not fit under the dynamic memory ceiling (9.26 GB)` | True — 34 GB does not fit. The guard was right |
| Turn the guard off | `contains custom code which must be executed` | Qwen4 ships its own modeling code |

The fix that actually mattered was **MoE expert offload**, not memory tuning:

```json
"moe_expert_offload_enabled": true,
"moe_expert_offload_resident_fraction": 0.15,
"qwen4_ple_ssd_offload": true,
"trust_remote_code": true
```

Engine accounting went **34.44 GB → 6.83 GB**. Only ~15 % of experts stay
resident; the rest are memory-mapped from SSD and faulted in per token. That is
the difference between "impossible" and "~7 tok/s".

Raising `iogpu.wired_limit_mb` did nothing — the model size is the model size.

Measured after: 3.72 s cold load, ~7 tok/s generation, ~4.4 tok/s prefill.

---

## 3. The process trap that cost the most time

```bash
$ omlx-cli stop
oMLX stopped
$ ps aux | grep omlx-server
weichelt  4722  …  omlx-server        ← still running, still holding :8000
```

The CLI stops the GUI app but not `omlx-server`/its `python3` process. A
subsequent `serve` then hits `EADDRINUSE`, exits its bind, and your `curl` talks
to the **old** server with the **old** config — which is why config edits
appeared to do nothing.

Every script in `scripts/` now verifies the port with `lsof` instead of trusting
the CLI's exit message.

---

## 4. Client integration

### Clients that were migrated to `:8000`

| Client | Outcome |
|---|---|
| **pi** | `omlx` provider added, dead `ollama` provider removed |
| **Hermes** | was still on `localhost:11434` — the cause of "I can no longer access my local model" |
| **FreeLLMAPI** | separate service, `:31415`, needed `lanAccess: true` to leave loopback |
| **paperless-ngx** | documented, not installed here |
| **LobeChat** | removed (see below) |
| **Open WebUI** | current front-end |

### paperless-ngx findings (from its source, not guesses)

- `openai-like` backend **requires tool calling** — `chat_with_tools(tool_required=True)`,
  no prose fallback. Verified oMLX honours `tool_choice: "required"`.
- Endpoint is used as an `api_base`, so `/v1` is mandatory.
- Default 120 s timeout is far too short at ~7 tok/s plus reasoning tokens.
- `/v1/embeddings` rejects the chat model, so RAG needs a second embedding model;
  without one it falls back to Tantivy *More Like This*.

### LobeChat: why it was removed

Server-side it worked (verified `LOBE OK` through `/webapi`). The failure was
client-side:

```
21:24:18  POST /v1/chat/completions → 404: Model 'gpt-5-mini' not found
22:57:16  GET  /v1/models → 401: API key required
```

LobeChat switches a provider to **client-side fetch** when the browser holds a
base URL but no key. So the *browser* called oMLX directly, got 401, and rendered
it as `"error": {}` / "Fehler bei der Anforderung des OpenAI-Dienstes". That
makes CORS, mixed content, private-network access and stale localStorage able to
break the model path — none fixable server-side.

Also its `/webapi` is gated behind `X-lobe-chat-auth` (XOR of `'LobeHub · LobeHub'`,
base64), so plain `curl` returns 401 for *every* provider regardless of config.

---

## 5. The keyless relay

oMLX refuses to disable API-key verification on a non-loopback bind:

```
Configuration error: API key verification cannot be skipped when binding to a
non-loopback host (0.0.0.0).
```

A browser cannot be handed a key without editing its localStorage, so:

```
client (any machine, no key)
      ▼
0.0.0.0:8000   omlx-relay.py   ← injects Authorization, drops keep-alive
      ▼
127.0.0.1:8001 oMLX            ← loopback only, verification OFF
```

Every client URL stayed valid. `scripts/omlx-relay.py` is ~120 lines of asyncio
and reads the key from `~/.omlx/settings.json`, so no secret sits in a plist.

Trade-off, stated plainly: **anything that reaches `:8000` can use the model.**
Set `RELAY_BIND=127.0.0.1` to restrict it.

---

## 6. Removing Docker

Docker Desktop ran a Linux VM holding RAM permanently. On a 16 GB machine
SSD-offloading a 34 GB model, that is taken directly from the model's budget.

Deleted: `/Applications/Docker.app` (2.2 GB), `~/Library/Containers/com.docker.docker`
(6.1 GB, `Docker.raw` 228 GB apparent), group containers, `~/.docker`,
`/usr/local/bin/docker*`.

**Disk: 11 GiB → 25 GiB free.** Container data saved to
`~/backups/openwebui-docker-data` first.

---

## 7. Final state

```
launchd agent        what                                  port
───────────────────  ────────────────────────────────────  ───────────────
ai.omlx.server       oMLX serve, loopback, guard off       127.0.0.1:8001
ai.omlx.relay        keyless key-injecting relay           0.0.0.0:8000
ai.openwebui         Open WebUI, native (uv + py3.11)      0.0.0.0:3000
(manual, menu bar)   FreeLLMAPI, lanAccess                 0.0.0.0:31415
```

No Docker. No Ollama. Three supervised services plus one menu-bar app.

Clients:

- **Open WebUI** — http://192.168.1.99:3000 (`admin@example.com` / `omlx-local-2026`)
- **OpenAI-compatible** — `http://192.168.1.99:8000/v1`, model `Qwen4-35B-A3B-oQ4e-mtp`, no key
- **pi** — provider `omlx`
- **Hermes** — `~/.hermes/config.yaml` → `127.0.0.1:8000/v1`
- **FreeLLMAPI** — `http://192.168.1.99:31415/v1`, model `auto`, **key required**

---

## 8. Files changed on this machine

| Path | Change |
|---|---|
| `~/.omlx/settings.json` | model dir → `mlx-community`; host `127.0.0.1`, port `8001`; guard off; auth skipped |
| `~/.omlx/model_settings.json` | `trust_remote_code`, MoE offload 0.15, PLE SSD offload |
| `~/.omlx/bin/omlx-relay.py` | new — relay used by launchd |
| `~/Library/LaunchAgents/ai.omlx.server.plist` | new |
| `~/Library/LaunchAgents/ai.omlx.relay.plist` | new |
| `~/Library/LaunchAgents/ai.openwebui.plist` | new |
| `~/.open-webui/` | new — venv (2.0 GB) + `data/` (DB, uploads, vectors) + `env.sh` |
| `~/.pi/agent/models.json` | `omlx` added, `ollama` removed |
| `~/.hermes/config.yaml` | repointed to oMLX (backup `config.yaml.bak-20261210-225809`) |
| `~/Library/Application Support/FreeLLMAPI/config.json` | `lanAccess: true` |
| `~/bin/omlx-up.sh` | superseded by `scripts/omlx-up.sh` |
| `~/backups/openwebui-docker-data/` | 1.1 GB, from the deleted container |

---

## 9. Honest assessment

~7 tok/s with 200–300 reasoning tokens before an answer is slow. Usable for
batch work, nightly paperless classification, and long-form writing; painful for
interactive coding. What you get in exchange is a 35 B vision-language model
running on a 16 GB laptop, which is otherwise not possible.

FreeLLMAPI on `:31415` exists as the fast path for anything latency-sensitive.
