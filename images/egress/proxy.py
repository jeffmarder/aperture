"""The Aperture egress proxy: the contained agent's only way out of its internal network.

Two listeners, nothing else:
  :3128  an HTTP CONNECT proxy. Each request must carry the worker's proxy token (Proxy-Authorization:
         Basic); the CONNECT target must be port 443 on an allowlisted host (label-anchored,
         see match.py). The bytes are then spliced through UNTOUCHED: no TLS interception, ever.
         Anthropic's terms forbid intermediating a user's Claude traffic, so the credential rides inside
         Claude Code's own TLS session and this proxy never sees it.
         Plain HTTP requests (non-CONNECT) are refused.
  :7410  a fixed relay to the brain's MCP endpoint (a Unix socket mounted at /run/aperture/mcp.sock), so
         the worker reaches its tools without any route to the host.

The decision binds to the CONNECT authority, the connection's real destination;
there's no Host header to trust because nothing is decrypted. Fail closed: no config, no token, an unknown
token, a disallowed host or any other port is a 403 (or 407 for auth) and logged. Each decision is one
JSON line on stdout: the feed.

Config (/config/egress.json, mounted read-only):
  {"tokens": {"<token>": {"agent": "agent-1", "allow": ["api.anthropic.com"]}}}
"""
import asyncio
import json
import os
import sys
import time

from match import host_match, parse_proxy_token

CONFIG = os.environ.get("EGRESS_CONFIG", "/config/egress.json")
MCP_SOCKET = os.environ.get("MCP_SOCKET", "/run/aperture/mcp.sock")
MAX_HEADER = 16 * 1024


def log(**kw):
    print(json.dumps({"at": round(time.time(), 3), **kw}), flush=True)


def load_config():
    try:
        with open(CONFIG) as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        log(event="config-error", error=str(e))
        return {"tokens": {}}


def decide(config, auth_header, target):
    """('allow'|'deny'|'auth', agent, host, port, reason) for a CONNECT target 'host:port'."""
    token = parse_proxy_token(auth_header)
    agent = (config.get("tokens") or {}).get(token) if token else None
    if not agent:
        return "auth", None, None, None, "no or unknown proxy token"
    host, _, port = target.rpartition(":")
    host = host.strip("[]").lower().rstrip(".")
    if not host or not port.isdigit():
        return "deny", agent.get("agent"), host, port, "malformed CONNECT target"
    if port != "443":
        return "deny", agent.get("agent"), host, port, "only port 443"
    if not any(host_match(p.lower(), host) for p in agent.get("allow") or []):
        return "deny", agent.get("agent"), host, port, "host not allowed"
    return "allow", agent.get("agent"), host, int(port), "allowlisted"


async def pipe(reader, writer):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def splice(r1, w1, r2, w2):
    await asyncio.gather(pipe(r1, w2), pipe(r2, w1), return_exceptions=True)


async def read_head(reader):
    head = b""
    while b"\r\n\r\n" not in head:
        chunk = await reader.read(4096)
        if not chunk:
            return None
        head += chunk
        if len(head) > MAX_HEADER:
            return None
    return head


async def handle_proxy(reader, writer):
    peer = writer.get_extra_info("peername")
    try:
        head = await asyncio.wait_for(read_head(reader), 10)
        if head is None:
            writer.close(); return
        lines = head.split(b"\r\n\r\n", 1)[0].decode("latin-1").split("\r\n")
        parts = lines[0].split(" ")
        headers = {}
        for l in lines[1:]:
            k, _, v = l.partition(":")
            headers[k.strip().lower()] = v.strip()
        if len(parts) != 3 or parts[0] != "CONNECT":
            log(event="refused", peer=str(peer), reason="not a CONNECT", line=lines[0][:120])
            writer.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"); await writer.drain(); writer.close(); return
        verdict, agent, host, port, reason = decide(load_config(), headers.get("proxy-authorization"), parts[1])
        log(event=verdict, agent=agent, host=host, port=port, reason=reason)
        if verdict == "auth":
            writer.write(b"HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"aperture\"\r\nContent-Length: 0\r\n\r\n")
            await writer.drain(); writer.close(); return
        if verdict != "allow":
            writer.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"); await writer.drain(); writer.close(); return
        try:
            ur, uw = await asyncio.wait_for(asyncio.open_connection(host, port), 15)
        except (OSError, asyncio.TimeoutError) as e:
            log(event="upstream-error", agent=agent, host=host, error=str(e))
            writer.write(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n"); await writer.drain(); writer.close(); return
        writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        await writer.drain()
        await splice(reader, writer, ur, uw)
    except (asyncio.TimeoutError, ConnectionError):
        writer.close()


async def handle_mcp(reader, writer):
    try:
        ur, uw = await asyncio.open_unix_connection(MCP_SOCKET)
    except OSError as e:
        log(event="mcp-relay-error", error=str(e)); writer.close(); return
    await splice(reader, writer, ur, uw)


async def main():
    s1 = await asyncio.start_server(handle_proxy, "0.0.0.0", 3128)
    s2 = await asyncio.start_server(handle_mcp, "0.0.0.0", 7410)
    log(event="listening", proxy=3128, mcp_relay=7410, mcp_socket=MCP_SOCKET)
    async with s1, s2:
        await asyncio.gather(s1.serve_forever(), s2.serve_forever())


if __name__ == "__main__":
    asyncio.run(main())
