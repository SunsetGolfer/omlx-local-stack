# Open WebUI (replaces LobeChat)

LobeChat was removed — its provider model is hard-wired to env vars and it
silently switches to **client-side fetch** when a browser has a base URL but no
key, which produced an empty `"error": {}` and "cannot connect" for every
non-key-bearing browser. Open WebUI proxies server-side, so the browser never
talks to oMLX at all.

## Install

```bash
docker volume create openwebui-data

docker run -d --name open-webui \
  --restart unless-stopped \
  -p 3000:8080 \
  -v openwebui-data:/app/backend/data \
  -e OPENAI_API_BASE_URL=http://192.168.1.99:8000/v1 \
  -e OPENAI_API_BASE_URLS=http://192.168.1.99:8000/v1 \
  -e OPENAI_API_KEY=sk-omlx-… \
  -e ENABLE_OLLAMA_API=false \
  -e DEFAULT_MODELS=Qwen4-35B-A3B-oQ4e-mtp \
  -e WEBUI_NAME="Local oMLX" \
  ghcr.io/open-webui/open-webui:main
```

UI: <http://localhost:3000> — also `http://192.168.1.99:3000` from any machine.
Open WebUI listens on **8080** inside the container; only the mapping differs.

`ENABLE_OLLAMA_API=false` matters: with it on, Open WebUI polls a dead Ollama at
`host.docker.internal:11434` and shows connection errors in the model list.

## First run

Open WebUI requires an account (v0.14.0). The **first** signup becomes admin.
This was already done during installation:

```
email:    admin@example.com
password: omlx-local-2026
```

Change it under Settings → Account, or reset by removing the volume:

```bash
docker rm -f open-webui && docker volume rm openwebui-data
```

For a no-login LAN setup (single shared user, everyone sees all chats):

```bash
-e WEBUI_AUTH=false
```

## Verified end to end

```bash
TOK=$(curl -s -X POST http://localhost:3000/api/v1/auths/signup \
  -H 'Content-Type: application/json' \
  -d '{"name":"Admin","email":"admin@example.com","password":"omlx-local-2026"}' \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])')

curl -s -H "Authorization: Bearer $TOK" http://localhost:3000/api/models
# [{"id":"Qwen4-35B-A3B-oQ4e-mtp","owned_by":"openai"}]

curl -s -X POST http://localhost:3000/api/chat/completions \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' \
  -d '{"model":"Qwen4-35B-A3B-oQ4e-mtp","messages":[{"role":"user","content":"Reply exactly: WEBUI OK"}],"stream":false}'
# -> "WEBUI OK"
```

Container → oMLX reachability (independent of the browser):

```bash
docker exec open-webui python3 -c "import urllib.request;print(urllib.request.urlopen('http://192.168.1.99:8000/v1/models').status)"
# 200
```

## Why this cannot repeat the LobeChat failure

| | LobeChat | Open WebUI |
|---|---|---|
| Who calls oMLX | the **browser**, if a base URL is set | always the **container** |
| Key handling | per-browser localStorage / env | env only |
| Failure mode | `"error": {}` (opaque fetch failure) | normal HTTP error surfaced in UI |

Because the browser never contacts oMLX, CORS, mixed content, private-network
access and localStorage staleness cannot break it.

## LobeChat cleanup

Removed: containers `lobe-chat`, `lobe-chat-old`, image `lobehub/lobe-chat:latest`
(reclaimed ~781 MB). `~/.pi/agent/models.json` was never LobeChat-dependent.
Open WebUI uses a **named volume**, so chats survive `docker rm` — unlike the
LobeChat container, which had no volumes at all.

## Changing the endpoint

Settings → Admin → Settings → Connections → OpenAI API: set the base URL there
instead of via env (the UI value wins), then refresh the model list with the
circular arrow next to the model dropdown.
