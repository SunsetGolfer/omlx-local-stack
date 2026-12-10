#!/usr/bin/env python3
"""Keyless relay for oMLX.

oMLX refuses to bind a non-loopback host unless API-key verification is on, so a
browser talking to it directly (LobeChat with a client-side base URL, any
"openai-compatible" web UI) gets 401 unless it stores the key.

This relay puts a keyless front door on the LAN and injects the key:

    client ──► 0.0.0.0:8000 (this relay) ──► 127.0.0.1:8001 (oMLX, keyless)

oMLX itself stays loopback-only and needs no key, so every local client keeps
working unchanged too.

Trade-off: anything that can reach the relay port can use the model. Bind it to
127.0.0.1 (RELAY_BIND) if you only want local access.

Usage:
    RELAY_BIND=0.0.0.0 RELAY_PORT=8000 UPSTREAM_PORT=8001 \
      OMLX_API_KEY=sk-omlx-... python3 omlx-relay.py
"""
import asyncio
import os
import sys

BIND = os.environ.get("RELAY_BIND", "0.0.0.0")
PORT = int(os.environ.get("RELAY_PORT", "8000"))
UPSTREAM_HOST = os.environ.get("UPSTREAM_HOST", "127.0.0.1")
UPSTREAM_PORT = int(os.environ.get("UPSTREAM_PORT", "8001"))
API_KEY = os.environ.get("OMLX_API_KEY", "")


def _key_from_settings():
    """Fall back to oMLX's own settings so the key never lives in a plist."""
    try:
        import json
        import pathlib

        p = pathlib.Path.home() / ".omlx" / "settings.json"
        return json.loads(p.read_text()).get("auth", {}).get("api_key", "") or ""
    except Exception:
        return ""


if not API_KEY:
    API_KEY = _key_from_settings()

# Headers we rewrite: force one request per connection so we never have to
# re-inject mid-stream on a keep-alive socket.
DROP = {b"connection", b"keep-alive", b"proxy-connection", b"transfer-encoding"}


def log(*a):
    print(*a, file=sys.stderr, flush=True)


async def pipe(reader, writer):
    try:
        while True:
            chunk = await reader.read(65536)
            if not chunk:
                break
            writer.write(chunk)
            await writer.drain()
    except (ConnectionResetError, BrokenPipeError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def handle(creader, cwriter):
    try:
        head = await creader.readuntil(b"\r\n\r\n")
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, ConnectionError):
        cwriter.close()
        return

    lines = head.split(b"\r\n")
    request_line = lines[0]
    peer = cwriter.get_extra_info("peername")
    peer = f"{peer[0]}:{peer[1]}" if peer else "?"
    try:
        log(f"{peer} {request_line.decode('latin-1')}")
    except Exception:
        pass
    headers = []
    has_auth = False
    content_length = 0

    for line in lines[1:]:
        if not line:
            continue
        name, _, value = line.partition(b":")
        key = name.strip().lower()
        if key in DROP:
            continue
        if key == b"authorization" and value.strip():
            has_auth = True
        if key == b"content-length":
            try:
                content_length = int(value.strip())
            except ValueError:
                content_length = 0
        headers.append((name, value))

    if API_KEY and not has_auth:
        headers.append((b"Authorization", b"Bearer " + API_KEY.encode()))

    out = [request_line]
    out += [name + b":" + value for name, value in headers]
    out.append(b"Connection: close")
    out.append(b"")
    out.append(b"")

    try:
        ureader, uwriter = await asyncio.open_connection(UPSTREAM_HOST, UPSTREAM_PORT)
    except OSError as e:
        log(f"upstream error: {e}")
        cwriter.write(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
        await cwriter.drain()
        cwriter.close()
        return

    uwriter.write(b"\r\n".join(out))
    await uwriter.drain()

    if content_length:
        try:
            body = await creader.readexactly(content_length)
            uwriter.write(body)
            await uwriter.drain()
        except (asyncio.IncompleteReadError, ConnectionError):
            pass

    await asyncio.gather(pipe(ureader, cwriter), pipe(creader, uwriter))


async def main():
    server = await asyncio.start_server(handle, BIND, PORT, limit=1 << 20)
    log(f"relay {BIND}:{PORT} -> {UPSTREAM_HOST}:{UPSTREAM_PORT} (key injected: {bool(API_KEY)})")
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
