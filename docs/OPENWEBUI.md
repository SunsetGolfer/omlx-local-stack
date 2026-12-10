# Open WebUI — native install (no Docker)

Docker was removed from this machine. Docker Desktop ran a Linux VM that held
several GB of RAM permanently, which on a **16 GB Mac serving a 34 GB MoE model
with SSD offload** is directly taken from the model's memory budget. It also
owned a 228 GB sparse disk image.

| | Docker | Native |
|---|---|---|
| Disk | `Docker.raw` (228 GB apparent, 6.1 GB on disk) + 2.2 GB app | 2.0 GB venv |
| RAM | Docker Desktop VM resident | just the Python process (~415 MB) |
| Startup | container → VM → app | launchd → app |
| Free disk after | **11 GiB** | **27 GiB** |

## Install

```bash
mkdir -p ~/.open-webui
cd ~/.open-webui
~/.local/bin/uv venv --python /opt/homebrew/bin/python3.11 venv
~/.local/bin/uv pip install --python ~/.open-webui/venv/bin/python open-webui
```

Python **3.11** on purpose — the system `python3` is 3.15, too new for several
dependencies.

`uv` is required in practice: plain `pip` resolves this dependency set slowly and
often ends up wanting to compile wheels.

## Start

```bash
set -a; . ~/.open-webui/env.sh; set +a
~/.open-webui/venv/bin/open-webui serve --host 0.0.0.0 --port 3000
```

Supervised by launchd: `~/Library/LaunchAgents/ai.openwebui.plist`
(`RunAtLoad` + `KeepAlive`).

```bash
launchctl load   ~/Library/LaunchAgents/ai.openwebui.plist
launchctl unload ~/Library/LaunchAgents/ai.openwebui.plist
launchctl kickstart -k gui/$(id -u)/ai.openwebui
```

### Two things launchd needs that the shell does not

1. **`WEBUI_SECRET_KEY`** — without it Open WebUI writes `/.webui_secret_key`
   relative to the cwd, and launchd's cwd is `/`:

   ```
   OSError: [Errno 30] Read-only file system: '/.webui_secret_key'
   ```

   Fix: set `WEBUI_SECRET_KEY` (and `WorkingDirectory`) in the plist. A fixed
   key also keeps sessions valid across restarts.

2. **`DATA_DIR`** — defaults relative, so set it explicitly to
   `~/.open-webui/data`. That directory *is* the database (`webui.db`), uploads,
   and vector store. Back it up; deleting it resets the instance.

## Configuration

`~/.open-webui/env.sh` (mirrored in the plist, since launchd does not read it):

```bash
export DATA_DIR="$HOME/.open-webui/data"
export OPENAI_API_BASE_URL="http://192.168.1.99:8000/v1"
export OPENAI_API_BASE_URLS="http://192.168.1.99:8000/v1"
export OPENAI_API_KEY="sk-omlx-…"
export ENABLE_OLLAMA_API="false"
export DEFAULT_MODELS="Qwen4-35B-A3B-oQ4e-mtp"
export WEBUI_NAME="Local oMLX"
export AIOHTTP_CLIENT_TIMEOUT="900"   # MoE offload is slow; default times out
```

`ENABLE_OLLAMA_API=false` matters — otherwise it polls a dead `:11434` and shows
connection errors.

`AIOHTTP_CLIENT_TIMEOUT=900` matters more: at ~7 tok/s with reasoning tokens, the
default timeout kills long answers.

## First run

Login: **admin@example.com / omlx-local-2026** — change it in Settings → Account.

No auth at all (shared, everyone sees all chats):

```bash
-e WEBUI_AUTH=false   # → in env.sh: export WEBUI_AUTH="false"
```

## Verified

```bash
curl -s -o /dev/null -w '%{http_code}\n' -L http://localhost:3000/     # 200

TOK=$(curl -s -X POST http://localhost:3000/api/v1/auths/signin \
  -H 'Content-Type: application/json' \
  -d '{"email":"admin@example.com","password":"omlx-local-2026"}' \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])')

curl -s -H "Authorization: Bearer $TOK" http://localhost:3000/api/models
# [("Qwen4-35B-A3B-oQ4e-mtp", "openai")]

curl -s -X POST http://localhost:3000/api/chat/completions \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' \
  -d '{"model":"Qwen4-35B-A3B-oQ4e-mtp","messages":[{"role":"user","content":"Reply exactly: SUPERVISED OK"}],"stream":false}'
# -> "SUPERVISED OK"
```

Open WebUI stays a **server-side proxy**: the browser only ever talks to `:3000`,
so CORS, mixed content and stale localStorage can never break the model path —
the failure mode that made LobeChat unusable.

## Docker removal (what was deleted)

```bash
osascript -e 'quit app "Docker"'
rm -rf /Applications/Docker.app
rm -rf ~/Library/Containers/com.docker.docker          # 6.1 GB, incl. Docker.raw
rm -rf ~/Library/Group\ Containers/group.com.docker
rm -rf ~/Library/Application\ Support/Docker\ Desktop
rm -rf ~/.docker
rm -f /usr/local/bin/docker*
```

Chat data from the container was copied out first to
`~/backups/openwebui-docker-data` (1.1 GB) — the account and settings there are
not reused by the native install, which starts with its own `DATA_DIR`.

Verify: `which docker` → nothing.

## Notes

- RAG uses a bundled `sentence-transformers/all-MiniLM-L6-v2` (~90 MB, downloaded
  at first start), not oMLX — the chat model has no embeddings endpoint. Local
  document search therefore still works with Docker gone.
- First start takes ~2 minutes while that model downloads; the port is not bound
  until it finishes.
- No `pip`/`uv` in the runtime path after install; delete `~/.open-webui/venv`
  and reinstall to upgrade, keeping `DATA_DIR`.
