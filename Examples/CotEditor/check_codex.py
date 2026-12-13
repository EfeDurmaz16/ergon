"""Exercise a trusted local Ergon server via Codex 0.172.0, without a turn."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import re
import shutil
import tempfile


async def probe(home, shelf, connect=None):
    folder = Path(__file__).parent.resolve()
    binary = folder.parent.parent / ".build/debug/ErgonShelf" if shelf else folder / ".build/Scripts/.CotEditorTools"
    if not connect and not binary.is_file():
        raise RuntimeError("Build the selected example first")
    codex = shutil.which("codex")
    if not codex:
        raise RuntimeError("codex must be on PATH")
    # No user configuration. Forward only the demo credential for Connect.
    env = {"HOME": home, "CODEX_HOME": home, "TMPDIR": home + "/tmp",
           "PATH": "/usr/bin:/bin:/opt/homebrew/bin"}
    Path(env["TMPDIR"]).mkdir()
    config = [
        "analytics.enabled=false",
        "feedback.enabled=false",
        "check_for_update_on_startup=false",
        'cli_auth_credentials_store="file"',
        'chatgpt_base_url="http://127.0.0.1:1"',
        'model_provider="offline"',
        'model_providers.offline.name="Offline"',
        'model_providers.offline.base_url="http://127.0.0.1:1/v1"',
        'model_providers.offline.supports_websockets=false',
        "mcp_servers.ergon.required=true",
    ]
    if connect:
        url = os.getenv("ERGON_URL", "http://127.0.0.1:4783")
        token = os.getenv("ERGON_CLIENT_TOKEN", "")
        if not re.fullmatch(r"http://127[.]0[.]0[.]1:[0-9]{1,5}", url) or not re.fullmatch(r"[A-Za-z0-9]{32,256}", token):
            raise RuntimeError("Expected a loopback ERGON_URL and a synthetic ERGON_CLIENT_TOKEN")
        env.update(ERGON_URL=url, ERGON_CLIENT_TOKEN=token)
    if connect == "http":
        config.extend([
            "mcp_servers.ergon.url=" + json.dumps(url + "/mcp"),
            'mcp_servers.ergon.bearer_token_env_var="ERGON_CLIENT_TOKEN"',
        ])
    else:
        if connect == "stdio":
            node = shutil.which("node")
            if not node:
                raise RuntimeError("node must be on PATH")
            binary = Path(node)
            script = folder.parent.parent / "Connect/src/stdio.ts"
            config.extend([
                "mcp_servers.ergon.args=" + json.dumps(["--experimental-strip-types", str(script)], ensure_ascii=False),
                'mcp_servers.ergon.env_vars=["ERGON_URL","ERGON_CLIENT_TOKEN"]',
            ])
        config.append("mcp_servers.ergon.command=" + json.dumps(str(binary), ensure_ascii=False))
    overrides = [arg for entry in config for arg in ("-c", entry)]
    proc = await asyncio.create_subprocess_exec(
        codex, "app-server", "--stdio", *overrides,
        cwd=home, env=env, stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, limit=2**22)

    async def send(obj):
        proc.stdin.write((json.dumps(obj) + "\n").encode())
        await proc.stdin.drain()

    async def rpc(i, method, params):
        await send({"id": i, "method": method, "params": params})
        while True:
            raw = await proc.stdout.readline()
            if not raw:
                raise RuntimeError("app-server exited during " + method)
            msg = json.loads(raw)
            if "id" in msg and "method" in msg:
                raise RuntimeError("Unexpected server request: " + msg["method"])
            if msg.get("id") == i:
                if "error" in msg:
                    raise RuntimeError(method + " failed")
                return msg["result"]

    try:
        await rpc(1, "initialize", {
            "clientInfo": {"name": "ergon_probe", "version": "0.1"},
            "capabilities": {"experimentalApi": True}})
        await send({"method": "initialized", "params": {}})
        thread = await rpc(2, "thread/start", {
            "ephemeral": True, "cwd": home, "sandbox": "read-only"})
        tid = thread["thread"]["id"]
        listing = await rpc(3, "mcpServerStatus/list", {
            "threadId": tid, "serverName": "ergon"})
        servers = [s for s in listing["data"] if s["name"] == "ergon"]
        if len(servers) != 1 or servers[0].get("runtimeStatus") != "connected":
            raise RuntimeError("Ergon MCP server did not connect")
        tools = servers[0]["tools"]
        expected = {"countWords": "Words: 4", "inspectLineEndings": "LF: 1, CRLF: 1"}
        arguments = {"text": "Bir iki\r\nüç\ndört"}
        malformed = {"text": "ş" * 32769}
        if shelf or connect:
            expected = {"books-searchBooks" if connect else "searchBooks": "Swift by Example"}
            arguments, malformed = {"query": "Swift"}, {"query": 7}
        if set(tools) != set(expected):
            raise RuntimeError("Unexpected tool list")
        for i, (name, want) in enumerate(expected.items(), 4):
            if tools[name]["annotations"]["readOnlyHint"] is not True:
                raise RuntimeError("Expected a read-only tool")
            result = await rpc(i, "mcpServer/tool/call", {
                "threadId": tid, "server": "ergon", "tool": name,
                "arguments": arguments})
            if result.get("isError") or result["content"][0]["text"] != want:
                raise RuntimeError("Incorrect result from " + name)
            if result.get("structuredContent") != {"value": want}:
                raise RuntimeError("Missing structured result from " + name)
            print(name, want)
        for i, invalid in enumerate(({}, malformed), 6):
            result = await rpc(i, "mcpServer/tool/call", {
                "threadId": tid, "server": "ergon", "tool": next(iter(expected)), "arguments": invalid})
            if not result.get("isError"):
                raise RuntimeError("Invalid text accepted")
    finally:
        proc.stdin.close()
        try:
            await asyncio.wait_for(proc.wait(), timeout=4)
        except asyncio.TimeoutError:
            # This private app-server can stall during shutdown under load.
            if proc.returncode is None:
                proc.kill()
            await asyncio.wait_for(proc.wait(), timeout=4)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--connect", choices=("stdio", "http"), help="Check the loopback Connect Books provider")
    mode.add_argument("--shelf", action="store_true", help="Check the SwiftPM ErgonShelf debug build")
    options = parser.parse_args()
    try:
        with tempfile.TemporaryDirectory() as home:
            asyncio.run(asyncio.wait_for(probe(home, options.shelf, options.connect), 60))
    except asyncio.TimeoutError:
        raise SystemExit("Codex probe timed out") from None
    except (RuntimeError, OSError) as error:
        raise SystemExit(str(error)) from None
