# Setup

Everything below is what was actually run on this machine, in order, with the
output you should expect. Paths are absolute and machine-specific — adjust for
your own user.

## 0. Prerequisites

```bash
# oMLX app installed
ls /Applications/oMLX.app/Contents/MacOS/omlx-cli
/Applications/oMLX.app/Contents/MacOS/omlx-cli --version   # → 0.8.5

# A HuggingFace MLX model on disk.
# This one arrived as: ~/.ollama/models/mlx-community/Qwen4-35B-A3B-oQ4e-mtp
# A valid MLX model directory contains:
#   config.json, model.safetensors.index.json, model-0000N-of-0000N.safetensors,
#   tokenizer_config.json, generation_config.json,
#   plus (for Qwen4) custom code: processing_qwen4.py, encoding_qwen4.py,
#        qwen4_detector.py, tokenization_qwen4.py
```

> **Directory layout matters.** oMLX discovers models one level below the given
> `--model-dir`. Pointing it at `~/.ollama/models` finds zero models, because
> that directory holds Ollama's `blobs/` + `manifests/` layout. You must point
> it at the folder *containing* the model directories:
> `--model-dir ~/.ollama/models/mlx-community`

## 1. Confirm the model is real MLX, not GGUF

```bash
du -sh ~/.ollama/models/mlx-community/Qwen4-35B-A3B-oQ4e-mtp
# 34G

ls ~/.ollama/models/mlx-community/Qwen4-35B-A3B-oQ4e-mtp/*.safetensors | wc -l
# 7
```

If you only have `blobs/sha256-*` files, you have GGUF and need to download an
MLX model instead. oMLX can do it:

```bash
/Applications/oMLX.app/Contents/MacOS/omlx-cli serve \
  --model-dir ~/models --hf-endpoint https://huggingface.co
```

## 2. Enable `trust_remote_code` (required for Qwen4)

`~/.omlx/model_settings.json`, per-model block:

```json
{
  "models": {
    "Qwen4-35B-A3B-oQ4e-mtp": {
      "trust_remote_code": true
    }
  }
}
```

Without this, loading fails with:

> The repository ... contains custom code which must be executed to correctly
> load the model. Please pass the argument `trust_remote_code=True`

You cannot pass it per-request — the API ignores `trust_remote_code` in the
JSON body. It must be in `model_settings.json` **before** the server starts.

## 3. Enable MoE expert offload (makes 34 GB fit in 16 GB)

Same file, same model block:

```json
{
  "moe_expert_offload_enabled": true,
  "moe_expert_offload_resident_fraction": 0.15,
  "qwen4_ple_ssd_offload": true
}
```

This is the whole trick. Qwen4-35B is a **Mixture-of-Experts** with 3B active
parameters per token. Only the routed experts need to be resident; the rest are
memory-mapped from SSD and loaded on demand.

Effect, as reported by oMLX's own accounting:

```
without offload:  34.44 GB  → rejected
with offload:      6.83 GB  → fits
```

`resident_fraction: 0.15` means ~15% of experts stay in RAM. Raise it for more
speed, lower it for more headroom. `0.15` was chosen to leave room for
FreeLLMAPI + macOS on a 16 GB machine.

## 4. Point oMLX at the right model directory

`~/.omlx/settings.json`:

```json
{
  "model": {
    "model_dirs": ["/Users/weichelt/.ollama/models/mlx-community"],
    "model_dir":  "/Users/weichelt/.ollama/models/mlx-community"
  }
}
```

## 5. Disable the memory guard (or size it correctly)

The guard computes a *dynamic* ceiling from currently-free RAM. With browsers,
FreeLLMAPI, and a hermes gateway resident, that ceiling came out at **3.58 GB** —
below the model's 6.83 GB, so it still refused to load.

Options, in order of preference:

| Setting | `memory.memory_guard_tier` | Behaviour |
|---|---|---|
| Off | `safe` + `prefill_memory_guard: false` + CLI `--memory-guard off` | no ceiling checks — chosen here |
| Fixed ceiling | `custom` + `memory_guard_custom_ceiling_gb: 8.0` | hard cap, ignores free-RAM math |
| Tier | `balanced` / `aggressive` | guard stays on, less headroom reserved |

`aggressive` still refused at 6 GB and 14 GB in testing because the dynamic
ceiling kept landing at 6.00 GB — the custom ceiling needs `tier: custom`
*and* the CLI flag, and the server rewrites `tier` back to `balanced` on some
restarts. Disabling the guard is the stable option on a 16 GB box that is also
running other services.

## 6. Start

```bash
no_hup_start() {
  nohup "/Applications/oMLX.app/Contents/MacOS/omlx-cli" serve \
    --model-dir /Users/weichelt/.ollama/models/mlx-community \
    --host 127.0.0.1 --port 8000 \
    --memory-guard off > /tmp/omlx.log 2>&1 &
}
```

Or just:

```bash
./scripts/omlx-up.sh
```

Healthy startup log (abridged):

```
INFO  omlx.model_discovery  qwen4_moe detected as mlx-vlm native text model
INFO  omlx.model_discovery  Discovered model: Qwen4-35B-A3B-oQ4e-mtp
                            (type: vlm, engine: vlm, size: 34.44GB, text-only: 33.56GB)
INFO  omlx.server           Memory guard tier: safe (guard off)
INFO  omlx.server           API key authentication: enabled
INFO  omlx.process_memory_enforcer  Process memory enforcer started
                                    (tier=safe, ceiling=0.0GB, interval=1.0s)
INFO  Application startup complete.
```

## 7. Verify

```bash
curl -s http://127.0.0.1:8000/v1/models
```

```json
{"object":"list","data":[{"id":"Qwen4-35B-A3B-oQ4e-mtp","object":"model",
 "created":1796910785,"owned_by":"omlx","model_type":"vlm","max_model_len":1048576}]}
```

Smoke test (first call loads the model, ~4 s; allow a long timeout):

```bash
curl -s --max-time 900 http://127.0.0.1:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"Qwen4-35B-A3B-oQ4e-mtp",
       "messages":[{"role":"user","content":"Hello! Reply in one short sentence."}],
       "max_tokens":50}'
```

```json
{"choices":[{"message":{"role":"assistant",
  "content":"Hello! How can I help you today?",
  "reasoning_content":"The user says hello and asks for a reply in one short sentence..."},
  "finish_reason":"stop"}],
 "usage":{"prompt_tokens":30,"completion_tokens":29,"total_tokens":59,
  "reasoning_tokens":19,"model_load_duration":3.72,"time_to_first_token":6.9,
  "generation_tokens_per_second":4.7}}
```

Note `reasoning_content` — it is a thinking model, and thinking tokens count
against `max_tokens`.

## 8. Wire up clients

pi (`~/.pi/agent/models.json`) — the `ollama` provider was removed, since the
server it pointed at no longer exists:

```json
{
  "providers": {
    "omlx": {
      "name": "oMLX (local MLX, Qwen4-35B-A3B MoE offload)",
      "baseUrl": "http://127.0.0.1:8000/v1",
      "api": "openai-completions",
      "apiKey": "sk-omlx-…",
      "headers": { "User-Agent": "pi-coding-agent" },
      "models": [{
        "id": "Qwen4-35B-A3B-oQ4e-mtp",
        "reasoning": true,
        "input": ["text", "image"],
        "contextWindow": 32768,
        "maxTokens": 8192
      }]
    }
  }
}
```

Auth note: `~/.omlx/settings.json` has `auth.skip_api_key_verification: true`,
so requests pass with or without the key. Keep it that way for localhost use,
or set a real key and stop using `skip_api_key_verification`.

## 9. API surface

oMLX is **not** Ollama-compatible. There is no `/api/tags`, no `/api/chat`:

```bash
curl -s http://127.0.0.1:8000/api/tags   # {"detail":"Not Found"}
```

Use the OpenAI-compatible paths instead:

| Ollama | oMLX |
|---|---|
| `GET  /api/tags` | `GET  /v1/models` |
| `POST /api/chat` | `POST /v1/chat/completions` |
| `POST /api/generate` | `POST /v1/completions` |
| `POST /api/embeddings` | `POST /v1/embeddings` |
| port `11434` | port `8000` |

Interactive OpenAPI browser: <http://127.0.0.1:8000/docs>
