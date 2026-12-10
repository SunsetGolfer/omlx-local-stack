# Connecting LobeChat to oMLX

LobeChat (`lobehub/lobe-chat:latest`, v1.143.3) is configured entirely through
container env vars. It replaces the previous Ollama wiring with an
OpenAI-compatible provider pointed at oMLX.

## Result

```
provider:  openai  (server-side, "OpenAI-compatible")
endpoint:  http://192.168.1.99:8000/v1
model:     Qwen4-35B-A3B-oQ4e-mtp   (reasoning + vision + function calling)
context:   32768 tokens
default:   openai/Qwen4-35B-A3B-oQ4e-mtp
```

## Environment

```bash
docker run -d --name lobe-chat \
  --restart unless-stopped -p 3210:3210 \
  -e FEATURE_FLAGS=-welcome_suggest \
  -e DEFAULT_AGENT_CONFIG='model=openai/Qwen4-35B-A3B-oQ4e-mtp;params.temperature=0.6;params.top_p=0.95' \
  -e ENABLED_OPENAI=1 \
  -e OPENAI_API_KEY=sk-omlx-…   # ~/.omlx/settings.json → auth.api_key \
  -e OPENAI_PROXY_URL=http://192.168.1.99:8000/v1 \
  -e OPENAI_MODEL_LIST='+Qwen4-35B-A3B-oQ4e-mtp=Qwen4 35B A3B (local MLX)<32768:reasoning:vision:fc>' \
  lobehub/lobe-chat:latest
```

### Why these variable names

LobeChat resolves provider settings generically
(`src/server/globalConfig/_deprecated.ts`):

```js
const providerUpper = provider.toUpperCase();
const modelList = process.env[`${providerUpper}_MODEL_LIST`];
config[provider] = {
  enabled: llmConfig[`ENABLED_${providerUpper}`],
  enabledModels: extractEnabledModels(modelList),
  ...
};
```

and the runtime resolves credentials in
`src/server/modules/ModelRuntime/index.ts`:

```js
let upperProvider = provider.toUpperCase();
if (!(`${upperProvider}_API_KEY` in llmConfig)) upperProvider = 'OPENAI';
const apiKey  = payload?.apiKey || llmConfig[`${upperProvider}_API_KEY`];
const baseURL = payload?.baseURL || process.env[`${upperProvider}_PROXY_URL`];
```

So `OPENAI_API_KEY` + `OPENAI_PROXY_URL` + `OPENAI_MODEL_LIST` are exactly the
right knobs — no UI setup required.

### Model list syntax

`parseModelString()` supports add/remove and capability annotations:

```
+id=Display Name<contextTokens:capability:capability>
-capability...   → remove
```

Capabilities recognised: `reasoning`, `vision`, `fc` (function call), `file`.

```
+Qwen4-35B-A3B-oQ4e-mtp=Qwen4 35B A3B (local MLX)<32768:reasoning:vision:fc>
```

which produces this model card:

```json
{"id":"Qwen4-35B-A3B-oQ4e-mtp",
 "displayName":"Qwen4 35B A3B (local MLX)",
 "contextWindowTokens":32768,
 "abilities":{"reasoning":true,"vision":true,"functionCall":true},
 "enabled":true,"type":"chat"}
```

`fc` matters: oMLX honours `tool_choice: "required"` and returns real
`tool_calls`, so plugins/MCP tool use works.

### Use the LAN IP, not `host.docker.internal`

`OPENAI_PROXY_URL` reaches the **browser** too, because LobeChat decides
per-provider whether to fetch client-side:

```js
// fetchOnClient = true when the client has a baseURL but no API key, etc.
return (!!endpointNotEmpty || !!apiKeyNotEmpty) &&
       ((!!endpointNotEmpty && !apiKeyNotEmpty) ||
        (fetchOnClient !== undefined && fetchOnClient));
```

With no key/baseURL in the browser it stays server-side, but any UI-entered
override switches it to client-side — and `host.docker.internal` does not
resolve in a browser. `http://192.168.1.99:8000/v1` resolves from both the
container and the browser, so it works in either mode.

## oMLX side prerequisites

- Bound beyond loopback: `OMLX_HOST=0.0.0.0 ./scripts/omlx-up.sh`
- API-key verification **enabled** (oMLX refuses `0.0.0.0` otherwise)
- CORS is already `*` in `~/.omlx/settings.json`, so browser-side fetches work

Verified from inside the container:

```bash
docker exec lobe-chat node -e "fetch('http://192.168.1.99:8000/v1/models',{headers:{Authorization:'Bearer sk-omlx-…'}}).then(r=>r.text()).then(console.log)"
# {"object":"list","data":[{"id":"Qwen4-35B-A3B-oQ4e-mtp",…}]}
```

## Do not test with curl — `/webapi/*` is authenticated

Every `POST /webapi/chat/<provider>` and `GET /webapi/models/<provider>` returns

```json
{"body":{"error":{"errorType":401},"provider":"openai"},"errorType":401}
```

to a plain `curl`, **regardless of how correct your provider config is**. The
routes are wrapped in `checkAuth`, which requires a header the browser
constructs:

```js
const LOBE_CHAT_AUTH_HEADER = 'X-lobe-chat-auth';
const SECRET_XOR_KEY = 'LobeHub · LobeHub';
// payload XOR-encoded with SECRET_XOR_KEY, then base64
const authorization = req.headers.get(LOBE_CHAT_AUTH_HEADER);
if (!authorization) throw AgentRuntimeError.createError(ChatErrorType.Unauthorized);
```

This cost real time during setup, because a 401 looks exactly like a bad API key.
If you need a scriptable check, call **oMLX directly**, not LobeChat.

### How to verify the config actually took effect

The server-rendered HTML already contains the resolved provider config — grep it:

```bash
curl -sL http://localhost:3210/ | grep -o '"openai\\":{[^}]*}' | head -1
# "openai":{"enabled":true,"enabledModels":["Qwen4-35B-A3B-oQ4e-mtp"],...

curl -sL http://localhost:3210/ | grep -o 'local MLX[^}]*}' | head -1
```

If your model id appears with `"enabled":true` and the right abilities, the
config is live and the UI will use it.

## Replaced configuration

| Before | After |
|---|---|
| `OLLAMA_PROXY_URL=http://192.168.1.99:11434` | *(removed — Ollama decommissioned)* |
| `OLLAMA_MODEL_LIST=+` | *(removed)* |
| `DEFAULT_AGENT_CONFIG=model=ollama/qwen4-cloudroom:latest` | `model=openai/Qwen4-35B-A3B-oQ4e-mtp` |

`OLLAMA_MODEL_LIST=+` was also producing a junk empty model card
(`{"id":"","displayName":""}`) in the provider list — removing the variable
fixed that.

The old container is preserved, stopped, as `lobe-chat-old`.

### Rollback

```bash
docker rm -f lobe-chat
docker rename lobe-chat-old lobe-chat
docker start lobe-chat
```

`docker inspect` output of the original container is in
`.lobe-chat-inspect.json` (gitignored).

## Caveat: nothing is persisted

This container has **no volumes** and **no `DATABASE_URL`**, so all chats and
settings live in the container's writable layer and die with `docker rm`. That
was already true before this change; env-driven provider config is what made the
setup work at all.

If you want history, add Postgres:

```yaml
services:
  lobe-chat:
    environment:
      DATABASE_URL: postgresql://postgres:pass@lobe-db:5432/lobe
      KEY_VAULTS_SECRET: <openssl rand -base64 32>
  lobe-db:
    image: pgvector/pgvector:pg17
    environment:
      POSTGRES_PASSWORD: pass
    volumes: ["lobe-db:/var/lib/postgresql/data"]
```

Without `KEY_VAULTS_SECRET`, keys entered in the UI cannot be encrypted at rest.

## Performance expectation

The model generates ~6.7 tok/s and emits reasoning tokens first. In LobeChat
that means a long "thinking" pause (tens of seconds) before the answer streams —
that is the model, not the wiring. FreeLLMAPI on `:31415` is the fast fallback
(`OPENAI_PROXY_URL=http://192.168.1.99:31415/v1` would work the same way, but
needs its own API key).
