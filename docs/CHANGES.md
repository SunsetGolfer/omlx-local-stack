# Changes made to this machine

A precise record of every modification, so it can be reverted or reproduced.

Date: 2026-12-10 · Machine: Apple M4, 16 GB, macOS 27.2.1

## Files modified

### `~/.omlx/settings.json`

| Key | Before | After |
|---|---|---|
| `model.model_dirs` | `["/Users/weichelt/.ollama/models"]` | `["…/models/mlx-community"]` |
| `model.model_dir` | `…/.ollama/models` | `…/models/mlx-community` |
| `memory.memory_guard_tier` | `balanced` | `safe` (guard off) |
| `memory.prefill_memory_guard` | `true` | `false` |
| `memory.memory_guard_custom_ceiling_gb` | `0.0` | `0.0` |
| `server.auto_start_on_launch` | `true` | `true` (unchanged) |

### `~/.omlx/model_settings.json` — model `Qwen4-35B-A3B-oQ4e-mtp`

| Key | Before | After | Why |
|---|---|---|---|
| `trust_remote_code` | `false` | **`true`** | Qwen4 ships custom modeling code |
| `moe_expert_offload_enabled` | `false` | **`true`** | 34.44 GB → 6.83 GB |
| `moe_expert_offload_resident_fraction` | `0.25` | `0.15` | leave RAM for other services |
| `qwen4_ple_ssd_offload` | `false` | **`true`** | offload PLE tables to SSD |

### `~/.pi/agent/models.json`

- **Added** provider `omlx` → `http://127.0.0.1:8000/v1`, model
  `Qwen4-35B-A3B-oQ4e-mtp` (`reasoning: true`, `input: [text, image]`,
  32 K context, 8 K max tokens).
- **Removed** provider `ollama` (pointed at `:11434`, now decommissioned).
- `providers.freellmapi` left intact — still the default provider.

### New: `~/bin/omlx-up.sh`

Idempotent launcher. Superseded by `scripts/omlx-up.sh` in this repo.

## Processes stopped

| Process | Count | Note |
|---|---|---|
| `ollama serve` | 3 | respawned each time by **Hollama.app** |
| `oMLX` (GUI app) | 1 | `kill -9`, was holding config state |
| `omlx-server` / `python3 :8000` | several | survived `omlx-cli stop` |
| `oMLX.app/Contents/MacOS/oMLX` | 1 | orphan from an earlier launch |

Memory reclaimed: several GB of RSS, measured before/after as
`Pages free: 221336` → `Pages active` dropping from 321k to 155k pages.

## System-level (optional, not required)

```bash
sudo sysctl iogpu.wired_limit_mb=14848
```

Set manually during debugging. **Does not fix anything** — the model size is the
model size. Resets on reboot. oMLX raises the Metal limit itself at startup
(`0.0GB -> 14.0GB`, cap 14.5GB).

## Not changed (deliberately)

- Ollama's 23 GB of GGUF blobs in `~/.ollama/models/blobs` — untouched, unused.
- `~/.hermes/.env` — no oMLX/ollama references, nothing to update.
- `~/.pi/agent/settings.json` — default provider remains `freellmapi`.
  Switch with `/model` in pi to use the local model.
- Odysseus (`~/odysseus/routes/cookbook_routes.py`) — still references
  `ollama serve`; needs updating separately if you want it on oMLX.

## Reverting

```bash
pkill -9 -f omlx
cd ~/.omlx && cp settings.json settings.json.bak   # if you kept one
```

The model files were never modified. Only JSON flags changed. To fully return to
the previous state: set `trust_remote_code: false`,
`moe_expert_offload_enabled: false`, restore `model_dirs` to
`~/.ollama/models`, and re-add the `ollama` provider to
`~/.pi/agent/models.json` (for the old GGUF setup).

## Restart persistence

`~/.omlx/settings.json` has `server.auto_start_on_launch: true`, so launching
`/Applications/oMLX.app` restores the server with these settings. `model_settings.json`
is read at engine-pool construction, so flags apply on the next server start.
