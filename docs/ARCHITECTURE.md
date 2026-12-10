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
