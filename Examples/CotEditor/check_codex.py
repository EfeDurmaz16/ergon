"""Exercise a trusted local Ergon stdio server via Codex 0.172.0, without a turn."""
import asyncio
import json
from pathlib import Path
import shutil
import tempfile


async def probe(home):
    binary = Path(__file__).parent.resolve() / ".build/Scripts/.CotEditorTools"
    if not binary.is_file():
        raise RuntimeError("Run build.sh first")
    codex = shutil.which("codex")
    if not codex:
        raise RuntimeError("codex must be on PATH")
    # No inherited credentials or user configuration. Disable Responses preconnect.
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
        'mcp_servers.ergon.command=' + json.dumps(str(binary), ensure_ascii=False),
        "mcp_servers.ergon.required=true",
    ]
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
                    raise RuntimeError(method + " " + str(msg["error"]))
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
        if set(tools) != set(expected):
            raise RuntimeError("Unexpected tool list")
        for i, (name, want) in enumerate(expected.items(), 4):
            if tools[name]["annotations"]["readOnlyHint"] is not True:
                raise RuntimeError("Expected a read-only tool")
            result = await rpc(i, "mcpServer/tool/call", {
                "threadId": tid, "server": "ergon", "tool": name,
                "arguments": {"text": "Bir iki\r\nüç\ndört"}})
            if result.get("isError") or result["content"][0]["text"] != want:
                raise RuntimeError("Incorrect result from " + name)
            print(name, want)
        for i, invalid in enumerate(({}, {"text": "ş" * 32769}), 6):
            result = await rpc(i, "mcpServer/tool/call", {
                "threadId": tid, "server": "ergon", "tool": "countWords", "arguments": invalid})
            if not result.get("isError"):
                raise RuntimeError("Invalid text accepted")
    finally:
        proc.stdin.close()
        try:
            await asyncio.wait_for(proc.wait(), timeout=4)
        except asyncio.TimeoutError:
            proc.terminate()
            await proc.wait()


if __name__ == "__main__":
    try:
        with tempfile.TemporaryDirectory() as home:
            asyncio.run(asyncio.wait_for(probe(home), 30))
    except asyncio.TimeoutError:
        raise SystemExit("Codex probe timed out") from None
    except (RuntimeError, OSError) as error:
        raise SystemExit(str(error)) from None
