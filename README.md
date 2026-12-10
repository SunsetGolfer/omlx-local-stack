# oMLX Local Stack

Running a **34 GB MLX model on a 16 GB Apple M4** — plus FreeLLMAPI — as the
local inference stack on this machine, replacing Ollama.

The interesting part is not that it runs. It's *why it didn't*, and the two
unrelated bugs that had to be fixed before a 34 GB model would load into 16 GB
of unified memory.

```
Hardware   Apple M4 · 16 GB unified memory · macOS 27.2.1
oMLX       0.8.5 (build 261204110725-macos26-27)
Model      Qwen4-35B-A3B-oQ4e-mtp   (35B total / 3B active MoE, VLM)
On-disk    34.44 GB (7 × safetensors)
Loaded     ≈ 6.8 GB resident  (MoE expert SSD offload)
Speed      ~7 tok/s generation, ~4.3 tok/s prefill
Ports      relay :8000 (keyless) -> oMLX 127.0.0.1:8001 · WebUI :3000 · FreeLLMAPI :31415
Runtime    launchd agents ai.omlx.server, ai.omlx.relay, ai.openwebui (no Docker)
```

---

## TL;DR

| Symptom | Actual cause | Fix |
|---|---|---|
| Model never appears | Pointed `--model-dir` at `~/.ollama/models` (Ollama blob layout), not the MLX subdirectory | Point at `.../models/mlx-community` |
| `does not fit under the dynamic memory ceiling (9.26 GB)` | Model is 34 GB; guard is *correctly* refusing | Enable **MoE expert offload** → 6.83 GB |
| `contains custom code which must be executed` | `trust_remote_code: false` in `model_settings.json`, Qwen4 ships custom modeling code | Set `trust_remote_code: true` |
| Guard still blocks at 3.58 GB | Other apps (FreeLLMAPI, Hollama, hermes) hold RAM, shrinking the dynamic ceiling | Disable guard, or free RAM |

---

## Documentation

- **[docs/SETUP.md](docs/SETUP.md)** — full setup walkthrough, config files, verification
- **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** — every error hit, verbatim, with the fix
- **[docs/PERFORMANCE.md](docs/PERFORMANCE.md)** — measured numbers, memory accounting, what to tune
- **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** — how the pieces talk, port map, API surface
- **[docs/PAPERLESS.md](docs/PAPERLESS.md)** — wiring paperless-ngx AI features to oMLX
- **[docs/LOBECHAT.md](docs/LOBECHAT.md)** — *(historical)* LobeChat wiring, removed
- **[docs/OPENWEBUI.md](docs/OPENWEBUI.md)** — Open WebUI, the current chat front-end

## Connecting clients

| Client | How |
|---|---|
| pi / OpenAI SDK | `baseUrl: http://127.0.0.1:8000/v1` |
| **paperless-ngx** | [docs/PAPERLESS.md](docs/PAPERLESS.md) — needs `openai-like` backend + tool calling |
| **Open WebUI** | [docs/OPENWEBUI.md](docs/OPENWEBUI.md) — **native** (no Docker), port 3000 |
| FreeLLMAPI | separate service on `:31415`, same schema |

Verified against this instance: `tool_choice: "required"` and strict
`json_schema` response format both work, so paperless's AI classifier
(which *requires* tool calls on the `openai-like` path) is compatible.

## Scripts

```bash
./scripts/omlx-up.sh        # idempotent start + readiness wait
./scripts/omlx-down.sh      # graceful stop (handles orphaned python server)
./scripts/omlx-verify.sh    # health check both services + smoke test
```

## Configs

| File | Purpose |
|---|---|
| [`configs/omlx-settings.json`](configs/omlx-settings.json) | `~/.omlx/settings.json` — server, model discovery, memory |
| [`configs/model-settings.json`](configs/model-settings.json) | `~/.omlx/model_settings.json` — **the MoE offload + trust_remote_code flags** |
| [`configs/pi-models.json`](configs/pi-models.json) | `~/.pi/agent/models.json` — client wiring |

Secrets are placeholders in the committed copies. Real keys stay in
`~/.omlx/settings.json` and are never committed.

---

## Why this repo exists

The failure modes here were all *misleading*:

- The first error blamed memory when the real problem was a wrong directory.
- The second error blamed the model size, which was true, but the answer wasn't
  "use a smaller model" — it was "this is an MoE, stream the inactive experts".
- The third error blamed "custom code" which sounds like a security problem but
  is just a one-line trust flag.

Each one is documented with the exact string and what it actually meant, because
search engines are not going to help with these.

## Related

Ollama is **not** installed/running as part of this stack anymore. The GGUF
blobs under `~/.ollama/models/blobs` are still on disk (23 GB) but unused —
see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#can-i-delete-the-old-ollama-blobs)
before deleting them.
