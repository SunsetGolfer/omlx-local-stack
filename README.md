# oMLX Local Stack

A 34 GB MLX model on a 16 GB Apple M4 — with **no Docker, no Ollama**, three
launchd services and a web UI, all running natively.

The interesting part is not that it runs. It's that every blocker was
**misleading**, and that Docker was quietly stealing the memory the model
needed.

```
Hardware   Apple M4 · 16 GB unified memory · macOS 27.2.1
oMLX       0.8.5 (build 261204110725-macos26-27)
Model      Qwen4-35B-A3B-oQ4e-mtp   (35B total / 3B active MoE, VLM)
On-disk    34.44 GB  →  loaded at ≈6.8 GB via MoE expert SSD offload
Speed      ~7 tok/s generation · ~4.4 tok/s prefill
Runtime    launchd only. No Docker, no Ollama. Survives reboot (auto-login on).
```

## Services

| Service | Port | Supervisor | Auth |
|---|---|---|---|
| oMLX | `127.0.0.1:8001` | `ai.omlx.server` | none (loopback) |
| keyless relay → oMLX | `0.0.0.0:8000` | `ai.omlx.relay` | none, injects key |
| Open WebUI | `0.0.0.0:3000` | `ai.openwebui` | account |
| FreeLLMAPI | `0.0.0.0:31415` | menu-bar app | bearer key |

**Use the model:** `http://192.168.1.99:8000/v1`, model `Qwen4-35B-A3B-oQ4e-mtp`,
no API key. Chat UI: <http://192.168.1.99:3000>.

```bash
curl http://192.168.1.99:8000/v1/chat/completions -H "Content-Type: application/json" \
  -d '{"model":"Qwen4-35B-A3B-oQ4e-mtp","messages":[{"role":"user","content":"hi"}],"max_tokens":120}'
```

Give it `max_tokens` ≥120 — it is a thinking model, and short caps return no
visible content (`finish_reason: "length"`, all budget spent on
`reasoning_content`).

## Documentation

| Doc | What it covers |
|---|---|
| **[docs/JOURNEY.md](docs/JOURNEY.md)** | **start here** — the whole migration, every wrong turn |
| [docs/SETUP.md](docs/SETUP.md) | step-by-step setup with real command output |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | every error encountered, verbatim, with the actual cause |
| [docs/PERFORMANCE.md](docs/PERFORMANCE.md) | measured tok/s, memory accounting, tuning levers |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | port map, data flow, relay design, LAN access, reboot behaviour |
| [docs/OPENWEBUI.md](docs/OPENWEBUI.md) | native install (uv + py3.11), launchd gotchas |
| [docs/PAPERLESS.md](docs/PAPERLESS.md) | paperless-ngx AI features (tool calling is mandatory) |
| [docs/HOMEASSISTANT.md](docs/HOMEASSISTANT.md) | Home Assistant from another machine — LiteLLM integration, tool-call loop |
| [docs/CHANGES.md](docs/CHANGES.md) | exact before/after of every file touched |
| [docs/LOBECHAT.md](docs/LOBECHAT.md) | *(historical)* why LobeChat was removed |

## Scripts

```bash
./scripts/omlx-up.sh        # start relay + oMLX, verify it actually serves
./scripts/omlx-down.sh      # stop both, verify ports are free
./scripts/omlx-verify.sh    # health check + live smoke test
```

## Configs

| File | Purpose |
|---|---|
| [`configs/omlx-settings.json`](configs/omlx-settings.json) | `~/.omlx/settings.json` — server, discovery, memory |
| [`configs/model-settings.json`](configs/model-settings.json) | the offload + `trust_remote_code` flags |
| [`configs/pi-models.json`](configs/pi-models.json) | client wiring |

Secrets are placeholders here. Real keys stay in `~/.omlx/settings.json`.

## The four things that actually mattered

1. **Point `--model-dir` at the model's parent**, not Ollama's blob tree.
2. **Enable MoE expert offload** — 34.44 GB → 6.83 GB. This is what makes it fit.
3. **`omlx-cli stop` lies** — it prints "stopped" while `omlx-server` keeps the
   port, so restarts silently serve stale config. Verify with `lsof`.
4. **Browser-side fetch is the enemy** — anything that calls the model from
   JavaScript must either carry a key or be proxied. Hence the relay, and hence
   Open WebUI instead of LobeChat.

## Reverting

```bash
launchctl unload ~/Library/LaunchAgents/ai.{omlx.server,omlx.relay,openwebui}.plist
```

Model files were never modified — only JSON flags. See
[docs/CHANGES.md](docs/CHANGES.md) for the per-file restore values.
