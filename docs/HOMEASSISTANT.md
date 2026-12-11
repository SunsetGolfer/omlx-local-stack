# Home Assistant (different machine) → oMLX

Home Assistant can drive oMLX as its conversation agent (Assist voice/text
assistant, automations via `conversation.process`, LLM-controlled intents).

Everything below was verified against the HA source, not from memory, and the
tool-call loop was exercised against this oMLX instance end to end.

## Which integration — and which ones do NOT work

| Integration | Custom endpoint? | Works with oMLX |
|---|---|---|
| **LiteLLM** (HA core ≥ **2026.8**) | yes, arbitrary URL | ✅ **recommended** |
| **Extended OpenAI Conversation** (HACS) | yes, `base_url` | ✅ works |
| OpenAI Conversation (HA core) | **no** | ❌ cannot |
| Ollama (HA core) | yes (host/port) | ❌ needs Ollama's `/api/chat` |

### Why the built-in OpenAI Conversation cannot be used

HA's `openai_conversation` hardcodes OpenAI's endpoint — there is no `base_url`
anywhere in the component:

```python
client = openai.AsyncOpenAI(
    api_key=entry.data[CONF_API_KEY],
    http_client=get_async_client(hass),
)          # ← no base_url
```

So it always talks to `api.openai.com`, regardless of what you enter. Do not try
to make it work; use LiteLLM instead.

### Why not the Ollama integration

It speaks Ollama's native API (`/api/chat`, `/api/tags`). oMLX only offers
OpenAI-compatible routes:

```bash
curl -s http://192.168.1.99:8000/api/tags    # {"detail":"Not Found"}
```

## Option A — LiteLLM integration (HA core ≥ 2026.8)

Added in HA **2026.8.0** (PR #172960). It is *not* tied to a real LiteLLM proxy:
it takes any OpenAI-compatible base URL, normalises it to `/v1`, and validates by
listing models.

1. **Settings → Devices & Services → Add Integration → LiteLLM**
2. URL: `http://192.168.1.99:8000/v1`
3. API key: anything non-empty (e.g. `omlx`) — the relay is keyless, but the
   OpenAI client refuses to run without one
4. Pick the model: `Qwen4-35B-A3B-oQ4e-mtp`
5. Assign it to **Assist** (Settings → Voice assistants → your pipeline →
   Conversation agent) or to a `conversation.process` automation

Why it fits:

```python
# _normalize_url / _get_models in the litellm config flow
client = AsyncOpenAI(base_url=url, api_key=api_key or PLACEHOLDER_API_KEY, ...)
models = [model.id async for model in client.models.list()]     # → our model
```

It then optionally calls `/model/info` to learn model *modes*; oMLX 404s there,
which is handled — the integration debug-logs and treats modes as unknown, so the
model stays available for chat.

## Option B — Extended OpenAI Conversation (HACS)

For HA below 2026.8. Install via HACS as a custom repository
(`jekalmin/extended_openai_conversation`), then add the integration with:

```yaml
Base URL:  http://192.168.1.99:8000/v1
API Key:   omlx
Model:     Qwen4-35B-A3B-oQ4e-mtp
```

Its config flow exposes `CONF_BASE_URL` explicitly, and it leaves `base_url`
unset only when it equals the OpenAI default — so pointing it elsewhere is the
supported path.

## Verified: HA's tool-call loop against oMLX

HA's LiteLLM entity does **non-streaming** `chat.completions.create()` with
`tools`, then iterates up to `MAX_TOOL_ITERATIONS`, feeding tool results back as
`role: "tool"` messages. That exact two-turn shape was executed here:

```python
# turn 1
{"model": MODEL, "user": "<conversation_id>", "tools": [HassTurnOn], "messages": [...]}
→ finish_reason: "tool_calls"
  tool_calls: [{"id":"call_a2307d23","type":"function",
                "function":{"name":"HassTurnOn","arguments":"{\"name\": \"kitchen light\"}"}}]

# turn 2 — assistant tool_call echoed back + role:tool result
{"messages": [user, assistant(tool_calls), {"role":"tool","tool_call_id":"call_…",
              "content":"Kitchen Light is now on"}], "tools": [...]}
→ finish_reason: "stop"
  content: "Done! The kitchen light is now on. 💡"
```

So intent control, entity queries and multi-step tool use all function.

## Requirements on the oMLX side

Nothing special — HA reaches the **keyless relay**:

```bash
curl http://192.168.1.99:8000/v1/models     # no Authorization header
```

- HA machine must reach `192.168.1.99:8000` (same LAN; no key, no CORS involved —
  HA calls server-side from Python)
- Use the **IP**, not `m4.fritz.box`: the hostname occasionally needs a slow
  mDNS/Fritz lookup and a first request can time out
- All bindings here are IPv4 only; if HA prefers IPv6 it must fall back

Sanity check from the HA machine (Terminal/SSH add-on):

```bash
curl -s http://192.168.1.99:8000/v1/models
```

## Latency expectations

Assist is interactive, and this model runs at ~7 tok/s with 200–300 reasoning
tokens before answering, so a spoken command takes **5–30 s**. That is workable
for automation-driven `conversation.process` calls and painful for voice
satellites.

Two levers:

- **Speed**: add FreeLLMAPI as a second LiteLLM entry
  (`http://192.168.1.99:31415/v1`, model `auto`, real bearer key) and use it for
  Assist, keeping oMLX for heavy/batch prompts.
- **Quality**: leave `max_tokens` alone; capping it low makes the model spend the
  entire budget on `reasoning_content` and return no visible text.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `Cannot connect` in the LiteLLM config flow | URL wrong — must be `http://192.168.1.99:8000/v1`, `:8001` is loopback-only and invisible to HA |
| `Invalid auth` | API key field empty and the endpoint actually requires one (not the case here) |
| Model missing from the dropdown | relay down; `curl` the URL from the HA machine |
| Assist answers but never controls devices | tools not passed — check the chosen model is the oMLX one, and that the pipeline has an LLM API/exposed entities |
| Timeouts | raise the integration's request timeout; first call after reboot also pays ~3.5 s model load |
