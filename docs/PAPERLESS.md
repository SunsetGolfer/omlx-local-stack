# Connecting Paperless-ngx to oMLX

Paperless-ngx has built-in AI features (document suggestions for title /
correspondent / tags / document type, plus RAG chat over your archive). They
speak an OpenAI-compatible API, so they can point at oMLX instead of OpenAI.

Everything below was verified against the oMLX instance on this machine and
against paperless-ngx `main` source (`src/paperless_ai/client.py`).

## Requirements

| Need | oMLX provides | Notes |
|---|---|---|
| `POST /v1/chat/completions` | ✓ | |
| **Tool calling with `tool_choice: "required"`** | ✓ verified | **hard requirement** — see below |
| `GET /v1/models` | ✓ | |
| Embeddings | ✗ for this model | optional, only needed for RAG chat |

### Why tool calling is mandatory

Paperless's AI client uses **different code paths per backend**
(`src/paperless_ai/client.py`):

- `ollama` backend → JSON-schema `format=` parameter, `think=False`
- `openai-like` backend → **`chat_with_tools(..., tool_required=True)`** via
  llama-index's `OpenAILike`, then `get_tool_calls_from_response(error_on_no_tool_call=True)`

So with `openai-like` there is no plain-text fallback: if the model does not emit
a `tool_calls` array, the request fails. Verified working on oMLX:

```bash
curl -s http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" -d '{
  "model":"Qwen4-35B-A3B-oQ4e-mtp",
  "messages":[{"role":"user","content":"Document title: Rechnung Strom Januar. Call the tool."}],
  "max_tokens":500,"temperature":0.0,
  "tools":[{"type":"function","function":{"name":"extract_document_metadata",
    "description":"extract",
    "parameters":{"type":"object","properties":{
      "title":{"type":"string"},"correspondent":{"type":"string"},
      "tags":{"type":"array","items":{"type":"string"}},
      "document_type":{"type":"string"}},"required":["title"]}}}],
  "tool_choice":"required"}'
```

→ `finish_reason: "tool_calls"`,
`arguments: {"title":"Rechnung Strom Januar","document_type":"Rechnung","tags":["Strom","Rechnung","Januar","Energie","Versorger"]}`

## Step 1 — make oMLX reachable from Paperless

Paperless's `PAPERLESS_AI_LLM_ENDPOINT` is used as an **`api_base`**, so the
`/v1` suffix is required:

```
http://<host>:8000/v1          ← correct
http://<host>:8000             ← wrong, results in /chat/completions 404
```

Pick the address based on where Paperless runs:

| Paperless runs… | Endpoint | oMLX bind |
|---|---|---|
| Docker Desktop (macOS), same machine | `http://host.docker.internal:8000/v1` | `127.0.0.1` works |
| Docker on Linux, same machine | `http://host.docker.internal:8000/v1` + `extra_hosts` | `0.0.0.0` |
| Another machine | `http://192.168.1.99:8000/v1` | `0.0.0.0` |

### Binding oMLX beyond loopback requires auth

oMLX refuses to start if you bind a non-loopback host while API-key verification
is disabled:

```
Configuration error: API key verification cannot be skipped when binding to a
non-loopback host (0.0.0.0).
```

That is a good default. To expose it, enable verification first:

```bash
python3 - <<'EOF'
import json
p = __import__('os').path.expanduser('~/.omlx/settings.json')
d = json.load(open(p))
d['auth']['skip_api_key_verification'] = False   # required for 0.0.0.0
json.dump(d, open(p, 'w'), indent=2)
EOF

omlx-local-stack/scripts/omlx-down.sh
OMLX_HOST=0.0.0.0 omlx-local-stack/scripts/omlx-up.sh
```

Verify from another machine:

```bash
curl -s -H "Authorization: Bearer sk-omlx-…" http://192.168.1.99:8000/v1/models
```

Without the header you now get `401 API key required` — as it should be.

## Step 2 — configure Paperless

Add to the **`webserver`** service **and** the `worker`/`scheduler` service of
your `docker-compose.yml` (AI tasks run in Celery; env on only one service gives
you a UI that works and background tasks that silently fail):

```yaml
services:
  webserver:
    environment:
      PAPERLESS_AI_ENABLED: "true"
      PAPERLESS_AI_LLM_BACKEND: "openai-like"
      PAPERLESS_AI_LLM_ENDPOINT: "http://host.docker.internal:8000/v1"
      PAPERLESS_AI_LLM_MODEL: "Qwen4-35B-A3B-oQ4e-mtp"
      PAPERLESS_AI_LLM_API_KEY: "sk-omlx-…"
      # 7 tok/s + visible reasoning => 120s default is far too low
      PAPERLESS_AI_LLM_REQUEST_TIMEOUT: "900"
      PAPERLESS_AI_LLM_CONTEXT_SIZE: "16384"
      PAPERLESS_AI_LLM_ALLOW_INTERNAL_ENDPOINTS: "true"
    extra_hosts:
      - "host.docker.internal:host-gateway"   # Linux Docker only
```

Restart, then `docker compose exec webserver env | grep PAPERLESS_AI`.

### Settings that actually matter

| Variable | Why this value |
|---|---|
| `PAPERLESS_AI_LLM_REQUEST_TIMEOUT` | **900**. The model does ~6.7 tok/s **and** emits reasoning tokens first. A classification call took **292 completion tokens** in testing — minutes, not seconds. The 120s default times out on any real document. |
| `PAPERLESS_AI_LLM_CONTEXT_SIZE` | **16384**. Paperless only sends this as `num_ctx` to Ollama, so for `openai-like` it mostly affects prompt construction. oMLX's own `sampling.max_context_window` (32768) is the real limit. |
| `PAPERLESS_AI_LLM_ALLOW_INTERNAL_ENDPOINTS` | `true` (default). Set to `false` and Paperless **blocks** `localhost`/private addresses — a classic silent failure. |
| `PAPERLESS_AI_LLM_EXTRA_PARAMS` | Leave empty unless needed. Passed through unvalidated, e.g. `{"reasoning_effort":"none"}` for reasoning models. |
| `PAPERLESS_AI_LLM_API_KEY` | Required. Paperless substitutes the literal `"fake"` if unset, which oMLX will reject with 401. |

## Step 3 — embeddings (optional)

The Qwen4 model is **not** an embedding model:

```bash
curl -s http://127.0.0.1:8000/v1/embeddings -d '{"model":"Qwen4-35B-A3B-oQ4e-mtp","input":"x"}'
# {"error":{"message":"Model '…' is not an embedding model. Use
#  /v1/chat/completions for LLM models.","type":"invalid_request_error"}}
```

So leave the embedding variables unset at first. Paperless degrades gracefully:
`ai_classifier.py` has a documented fallback —

> "Rank-based fallback when no embedding backend is configured. Uses Tantivy's
> More Like This (term-overlap similarity) instead of vector similarity."

Suggestions still work; only RAG **chat over your archive** (`paperless_ai/chat.py`)
and better similar-document retrieval need vectors.

To enable them, load a real embedding model into oMLX and point the embedding
vars at the same endpoint:

```yaml
PAPERLESS_AI_LLM_EMBEDDING_BACKEND: "openai-like"
PAPERLESS_AI_LLM_EMBEDDING_ENDPOINT: "http://host.docker.internal:8000/v1"
PAPERLESS_AI_LLM_EMBEDDING_MODEL: "Qwen3-Embedding-0.6B-4bit"   # must be an embedding model
PAPERLESS_AI_LLM_EMBEDDING_API_KEY: "sk-omlx-…"
```

oMLX serves multiple models (`/admin/api/hf/download` or the UI can pull one),
so the chat model and embedding model can coexist on `:8000`. Memory is the
constraint — a 0.6B embedding model needs <1 GB, acceptable next to the 6.8 GB
chat model.

`PAPERLESS_LLM_INDEX_TASK_CRON` (default `10 2 * * *`) controls when embeddings
are (re)built. At this speed, the first full index of a large archive will take
a long time. Start with a small library or run it overnight.

## Step 4 — verify

From inside the container, before touching the Paperless UI:

```bash
docker compose exec webserver python -c "
import httpx, os
r = httpx.get(os.environ['PAPERLESS_AI_LLM_ENDPOINT'] + '/models',
  headers={'Authorization': 'Bearer ' + os.environ['PAPERLESS_AI_LLM_API_KEY']},
  timeout=30)
print(r.status_code, r.text[:300])
"
```

Then use the UI: open a document → **AI suggestions**. Expect a **multi-minute
wait** on first use (model load ~4 s, then generation at ~6.7 tok/s).

Check the worker log, not just the browser:

```bash
docker compose logs -f webserver worker | grep -iE "paperless_ai|LLM|timeout"
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `404 Not Found` on `/chat/completions` | endpoint lacks `/v1` | `http://host:8000/v1` |
| `401 API key required` | key missing/wrong, or `skip_api_key_verification` off | set `PAPERLESS_AI_LLM_API_KEY` to oMLX's `auth.api_key` |
| `Connection refused` from container | oMLX bound to `127.0.0.1` only, or Linux Docker without `host-gateway` | bind `0.0.0.0` + auth, add `extra_hosts` |
| Endpoint blocked / `URL not allowed` | `ALLOW_INTERNAL_ENDPOINTS=false` | set to `true` |
| Timeouts, no suggestions | 120s default at ~6.7 tok/s | `REQUEST_TIMEOUT=900` |
| `error_on_no_tool_call` / empty suggestions | model answered in prose instead of a tool call | already verified OK here; if it regresses, check `tool_choice` handling or try `temperature: 0` via `EXTRA_PARAMS` |
| Suggestions appear in the UI but workflows do nothing | env only on `webserver` | duplicate env to `worker` |
| Very slow first suggestion | MoE expert paging + cold load | expected; subsequent calls reuse the loaded model |

## Honest expectations

At ~6.7 tok/s with a reasoning model that spends 200–300 tokens before answering,
a single document classification takes **30 s – 3 min**. That is usable for
nightly workflows and "suggest metadata" on demand, and painful for interactive
bulk-tagging of hundreds of documents.

If throughput matters more than the 35B model, point Paperless at FreeLLMAPI
(`http://host.docker.internal:31415/v1`, model `auto`) instead — same
OpenAI-compatible interface, cloud-speed, and it routes to a free model. Both
targets use identical Paperless settings; only `ENDPOINT`/`MODEL`/`API_KEY`
change, so you can switch without reconfiguring anything else.
