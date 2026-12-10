# Troubleshooting

Every error actually encountered on this machine, verbatim, with the real cause.
These messages are misleading; that is the point of this document.

---

## "No models found"

```
Error: No models found in /Users/weichelt/.ollama/models,
/Users/weichelt/.cache/huggingface/hub. Add models to serve them.
```

**Not a format problem.** `~/.ollama/models` is Ollama's layout:

```
~/.ollama/models/
├── blobs/sha256-…        ← GGUF weights, opaque filenames
├── manifests/registry.ollama.ai/…
└── mlx-community/Qwen4-35B-A3B-oQ4e-mtp/   ← the actual MLX model
```

oMLX looks **one level down** for directories containing `config.json`. At
`~/.ollama/models` it finds `blobs/`, `manifests/` — none of which are models.

**Fix:** point at the parent of the model directory.

```bash
--model-dir /Users/weichelt/.ollama/models/mlx-community
```

Verify your target really is MLX:

```bash
ls <model-dir>/<model>/{config.json,model.safetensors.index.json}
```

---

## "does not fit under the dynamic memory ceiling"

Three different variants of this, each with a different cause.

### 3a. Without MoE offload — genuinely too big

```
Model 'Qwen4-35B-A3B-oQ4e-mtp' (34.44GB) does not fit under the dynamic
memory ceiling (9.26GB). Close other apps to free RAM (macOS and other apps
leave oMLX 9.25GB of the 14.50GB static cap, and oMLX itself uses 180.50MB of
that), raise memory_guard_tier (safe → balanced → aggressive), or use a smaller
model.
```

**This error is correct.** 34 GB into 16 GB does not go. Raising the guard is
the *wrong* fix — see 3c.

**Fix:** `moe_expert_offload_enabled: true` (+ `resident_fraction`), which
brings the resident requirement to 6.83 GB.

### 3b. With offload, guard still too tight

```
Model '…' (6.83GB) does not fit under the dynamic memory ceiling (3.58GB).
Close other apps to free RAM (macOS and other apps leave oMLX 3.57GB of the
10.00GB static cap, and oMLX itself uses 207.91MB of that)…
```

Now the model fits the *hardware* but not the guard's *dynamic* ceiling, which
is `free_RAM_now − reserve`. FreeLLMAPI, Hollama, and a hermes gateway were
holding several GB.

**Fix, cheapest:** close those apps.
**Fix, stable:** disable the guard.

```json
"memory": {
  "memory_guard_tier": "safe",
  "prefill_memory_guard": false,
  "memory_guard_custom_ceiling_gb": 0.0
}
```

```bash
omlx-cli serve … --memory-guard off      # CLI flag is what actually sticks
```

### 3c. Raising the ceiling silently does nothing

Observed repeatedly: setting `memory_guard_custom_ceiling_gb` to 4 → 6 → 14 → 50,
restarting, and still getting:

```
… does not fit under the static/dynamic memory ceiling (14.00GB)…
```

even though `settings.json` clearly said `50.0`.

**Cause:** the ceiling only applies when `memory_guard_tier == "custom"`, and
the server *rewrites the tier back to `balanced`* on some restart paths — so
the custom value is ignored. Also, `tier: "custom"` set only in the file is
overwritten by CLI-flag defaults at launch.

**What did not work:** editing `settings.json` alone; `--memory-guard aggressive
--memory-guard-gb {4,6,14}`; `--memory-guard off` while a stale server was
still bound to `:8000`.

**What worked:** kill every process, confirm the port is free, then start with
`--memory-guard off` and leave `prefill_memory_guard: false`.

```bash
pkill -9 -f omlx; sleep 3
lsof -i :8000 -sTCP:LISTEN     # must print nothing
```

---

## "Address already in use"

```
ERROR:    [Errno 48] Address already in use
```

`omlx-cli stop` said **"oMLX stopped"** but the actual server survived:

```
$ omlx-cli stop
oMLX stopped
$ ps aux | grep oMLX
weichelt  4722  …  omlx-server          ← still here
$ lsof -i :8000
python3.1  4722  …  TCP localhost:irdmi (LISTEN)
```

The CLI stops the GUI app (`/Applications/oMLX.app/Contents/MacOS/oMLX`) but not
`omlx-server`, and not the `python3` process holding the socket. Worse: the
restart then *appears* to work — `curl /v1/models` responds — because you are
talking to the **old** server with the **old** config. That is why edits kept
seeming to have no effect.

**Fix:**

```bash
pkill -9 -f omlx
lsof -i :8000 -sTCP:LISTEN || echo "free"
```

Always confirm the port is free before drawing conclusions from a config change.

---

## "contains custom code which must be executed"

```
Model 'Qwen4-35B-A3B-oQ4e-mtp' failed to load: The repository
/Users/weichelt/.ollama/models/mlx-community/Qwen4-35B-A3B-oQ4e-mtp contains
custom code which must be executed to correctly load the model.
…
Please pass the argument `trust_remote_code=True` to allow custom code to be run.
```

Qwen4 ships its own modeling code (`qwen4_detector.py`, `processing_qwen4.py`,
`encoding_qwen4.py`, `tokenization_qwen4.py`). mlx-lm refuses to execute it by
default.

**Fix:** `~/.omlx/model_settings.json`

```json
{ "models": { "Qwen4-35B-A3B-oQ4e-mtp": { "trust_remote_code": true } } }
```

**This cannot be passed per request.** Both of these fail:

```bash
-d '{"model":"…","trust_remote_code":true,…}'      # ignored
-d '{"model":"…","messages":[…] ,"trust_remote_code":true}'
```

It is a load-time setting. Edit the file, then restart the server.

Only enable this for models you trust — it executes Python from the model
directory.

---

## "is unavailable after a previous load failure"

```
Model '…' is unavailable after a previous load failure: …
Reload models after fixing the files to retry.
```

The engine caches the failure per model. Fixing `model_settings.json` is not
enough; you must restart the server so the engine pool is rebuilt.

```bash
pkill -9 -f omlx; sleep 3; ./scripts/omlx-up.sh
```

Deleting `~/.omlx/stats.json` is *not* required (it only holds token counters)
but was tried here while hunting the cause; it changes nothing.

---

## `PyTorch was not found` on every start

```
[transformers] PyTorch was not found. Models won't be available and only
tokenizers, configuration and file/data utilities can be used.
```

Harmless. It comes from the `transformers` import used for tokenizer/config
parsing. MLX inference does not use PyTorch. Ignore it.

Do not install PyTorch to silence it — you would be adding a multi-GB dependency
that this stack never executes.

---

## Guard tier names are not accepted as written

```
omlx-cli: error: unrecognized arguments: --memory-guard-tier safe
```

The flag is `--memory-guard`, not `--memory-guard-tier`:

```bash
omlx-cli serve --memory-guard {off,safe,balanced,aggressive} [--memory-guard-gb N]
```

---

## `sudo sysctl iogpu.wired_limit_mb=14848` does not help

Raising the Metal wired limit was tried (`0 → 14848`) and the error did not
change. Because:

- it only lifts the Metal *allocation cap*, not the guard's ceiling, and
- it is reset on reboot, and
- the 34 GB figure is real regardless of the cap.

**MoE offload is what makes this fit.** The sysctl is unnecessary. If you do
want it, it requires interactive sudo:

```bash
sudo sysctl -w iogpu.wired_limit_mb=14848
```

Note the guard itself *also* raises the Metal limit at startup, visible as:

```
INFO omlx.process_memory_enforcer Metal wired limit raised: 0.0GB -> 14.0GB
                                    (target=14.0GB, iogpu sysctl cap=14.5GB)
```

---

## Can I delete the old Ollama blobs?

`~/.ollama/models/blobs` holds **23 GB** of GGUF weights that this stack does not
use. They are safe to delete *only* if you are sure no other tool references
them.

```bash
du -sh ~/.ollama/models                # 23G
du -sh ~/.ollama/models/mlx-community  # 34G  ← keep this
du -sh ~/.ollama/models/blobs          # what you'd actually reclaim
```

Do **not** delete `~/.ollama/models` wholesale — the MLX model lives inside it.
That layout happened because the model was downloaded into Ollama's tree; you
may prefer to move `mlx-community/` somewhere neutral (e.g. `~/models`) and
update `model_dirs`.

---

## Ollama keeps coming back

`ollama serve` was killed three times and each time a new PID appeared — the
Hollama.app desktop app respawns it. Killing `ollama serve` is not durable; quit
Hollama.app, or `launchctl` the service if it was installed that way.

```bash
osascript -e 'quit app "Hollama"'
```

---

## FreeLLMAPI returns `{"error":{"message":"Invalid API key"}}`

The `Authorization` header was missing. It is required on every request, even on
localhost:

```bash
curl -s http://127.0.0.1:31415/v1/models \
  -H "Authorization: Bearer <your-freellmapi-key>"
```

The key lives in `~/.pi/agent/models.json` under
`providers.freellmapi.apiKey`.

---

## "I can no longer access my local model" after switching to oMLX

The model server was fine. **Hermes** (`~/.hermes/config.yaml`) still pointed at
Ollama's dead port:

```yaml
model:
  api_key: ollama
  base_url: http://localhost:11434/v1
  default: hf.co/google/gemma-4-12B-it-qat-q4_0-gguf:Q4_0
```

Every client that was moved to oMLX works, but anything still addressing
`:11434` gets connection-refused — and a UI often renders that as
"model not available" rather than a connection error.

Fix:

```yaml
model:
  api_key: sk-omlx-…
  base_url: http://127.0.0.1:8000/v1
  default: Qwen4-35B-A3B-oQ4e-mtp
  provider: custom
providers:
  omlx:
    api: http://127.0.0.1:8000/v1
    default_model: Qwen4-35B-A3B-oQ4e-mtp
    api_key: sk-omlx-…
    models: [Qwen4-35B-A3B-oQ4e-mtp]
```

Then restart the **supervised** gateway — do not run it in a shell:

```bash
~/.hermes/hermes-agent/venv/bin/python -m hermes_cli.main gateway restart
```

`gateway run --replace` from a shell refuses (and explains why): it leaves an
orphan dispatcher that escapes the launchd service and writes to the same kanban
DB concurrently, risking corruption.

Config is validated with PyYAML from the Hermes venv, since the system python3
has no `yaml` module:

```bash
~/.hermes/hermes-agent/venv/bin/python -c "import yaml;print(yaml.safe_load(open('$HOME/.hermes/config.yaml'))['model'])"
```

### Also true: reasoning eats small `max_tokens`

With `max_tokens: 20` the model returned `finish_reason: "length"` and **no**
`content` — all 20 tokens went to `reasoning_content`. This looks like a broken
endpoint but is just the thinking budget. Give it ≥120 for short checks.
