"""Call Maccy's existing Get intent through Codex's app-server, without a model turn.

Connect `verify` covers the happy path (see README). This probe adds the rejected inputs,
the two-app session with CotEditor, and a JSON Lines transcript of every frame.
"""
import asyncio
import json
import shutil
import tempfile
import time
from pathlib import Path

ITEMS = {1: "İkinci uygulama: Maccy", 2: "Ergon synthetic item two", 3: "Ergon synthetic item one"}


def entity(text):
    # JSONEncoder omits nil, so a plain text item has only `text`.
    return {"text": text}


async def probe(home, binary, transcript, coteditor=None):
    codex = shutil.which("codex")
    if not codex:
        raise RuntimeError("codex must be on PATH")
    env = {"HOME": home, "CODEX_HOME": home, "TMPDIR": home + "/tmp", "PATH": "/usr/bin:/bin:/opt/homebrew/bin"}
    Path(env["TMPDIR"]).mkdir()
    # Same isolated, offline settings as the CotEditor check. Only the server block names Maccy.
    config = [
        "analytics.enabled=false", "feedback.enabled=false", "check_for_update_on_startup=false",
        'cli_auth_credentials_store="file"', 'chatgpt_base_url="http://127.0.0.1:1"',
        'model_provider="offline"', 'model_providers.offline.name="Offline"',
        'model_providers.offline.base_url="http://127.0.0.1:1/v1"',
        "model_providers.offline.supports_websockets=false",
        "mcp_servers.maccy.required=true",
        "mcp_servers.maccy.command=" + json.dumps(str(binary)),
        'mcp_servers.maccy.args=["mcp","enable-testing"]',
    ]
    if coteditor:
        # The first app. Adding Maccy next to it is this block plus the one above, nothing else.
        config += ["mcp_servers.coteditor.required=true", "mcp_servers.coteditor.command=" + json.dumps(str(coteditor))]
    overrides = [arg for entry in config for arg in ("-c", entry)]
    started = time.perf_counter()
    proc = await asyncio.create_subprocess_exec(
        codex, "app-server", "--stdio", *overrides, cwd=home, env=env,
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, limit=2**22)

    def log(direction, frame):
        transcript.write(json.dumps({"dir": direction, "frame": frame}, ensure_ascii=False) + "\n")

    async def send(obj):
        log("to-codex", obj)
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
                log("from-codex", msg)
                if "error" in msg:
                    raise RuntimeError(method + " failed")
                return msg["result"]

    try:
        await rpc(1, "initialize", {"clientInfo": {"name": "ergon_maccy", "version": "0.1"},
                                    "capabilities": {"experimentalApi": True}})
        await send({"method": "initialized", "params": {}})
        tid = (await rpc(2, "thread/start", {"ephemeral": True, "cwd": home, "sandbox": "read-only"}))["thread"]["id"]
        ready = time.perf_counter()
        listing = await rpc(3, "mcpServerStatus/list", {"threadId": tid, "serverName": "maccy"})
        servers = [s for s in listing["data"] if s["name"] == "maccy"]
        if len(servers) != 1 or servers[0].get("runtimeStatus") != "connected":
            raise RuntimeError("Maccy MCP server did not connect")
        tools = servers[0]["tools"]
        if set(tools) != {"getClipboardItem"} or tools["getClipboardItem"]["annotations"]["readOnlyHint"] is not True:
            raise RuntimeError("Expected exactly one read-only getClipboardItem tool")
        discovered = time.perf_counter()
        calls = []
        for i, (number, text) in enumerate(ITEMS.items(), 4):
            before = time.perf_counter()
            result = await rpc(i, "mcpServer/tool/call", {"threadId": tid, "server": "maccy",
                                                          "tool": "getClipboardItem", "arguments": {"number": number}})
            calls.append((time.perf_counter() - before) * 1000)
            if result.get("isError") or result.get("structuredContent") != {"value": entity(text)}:
                raise RuntimeError(f"Incorrect result for item {number}")
            print(f"getClipboardItem({number}) -> {json.dumps(result['structuredContent'], ensure_ascii=False)}")
        # The app's policy, not the client, rejects these. Number 4 would trap inside Get itself.
        for i, arguments in enumerate(({"number": 4}, {"number": 0}, {"number": "1"}, {}), 7):
            result = await rpc(i, "mcpServer/tool/call", {"threadId": tid, "server": "maccy",
                                                          "tool": "getClipboardItem", "arguments": arguments})
            if not result.get("isError"):
                raise RuntimeError(f"Accepted invalid arguments {arguments}")
            print(f"getClipboardItem({json.dumps(arguments)}) -> rejected")
        if coteditor:
            listing = await rpc(11, "mcpServerStatus/list", {"threadId": tid, "serverName": "coteditor"})
            servers = [s for s in listing["data"] if s["name"] == "coteditor"]
            if len(servers) != 1 or servers[0].get("runtimeStatus") != "connected":
                raise RuntimeError("CotEditor MCP server did not connect")
            result = await rpc(12, "mcpServer/tool/call", {"threadId": tid, "server": "coteditor",
                                                           "tool": "countWords", "arguments": {"text": "Bir iki\r\nüç\ndört"}})
            if result.get("isError") or result.get("structuredContent") != {"value": "Words: 4"}:
                raise RuntimeError("Incorrect CotEditor result in the shared session")
            print("coteditor countWords -> Words: 4 (same Codex session)")
        print(json.dumps({"startupMs": round((ready - started) * 1000), "discoveryMs": round((discovered - ready) * 1000),
                          "firstCallMs": round(calls[0]), "warmMs": [round(c) for c in calls[1:]]}))
    finally:
        proc.stdin.close()
        try:
            await asyncio.wait_for(proc.wait(), timeout=4)
        except asyncio.TimeoutError:
            if proc.returncode is None:
                proc.kill()
            await asyncio.wait_for(proc.wait(), timeout=4)


if __name__ == "__main__":
    import argparse
    folder = Path(__file__).parent.resolve()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=folder / ".build/out/Products/Debug/Maccy")
    parser.add_argument("--transcript", type=Path, default=folder / ".build/codex-transcript.jsonl")
    parser.add_argument("--coteditor", type=Path, help="Also connect the CotEditor example server in the same session")
    options = parser.parse_args()
    binary, out = options.binary, options.transcript
    coteditor = options.coteditor.resolve() if options.coteditor else None
    if coteditor and not coteditor.is_file():
        raise SystemExit("Build Examples/CotEditor first")
    if not binary.is_file():
        raise SystemExit("Run ./build.sh <maccy checkout> first")
    try:
        with tempfile.TemporaryDirectory() as home, out.open("w") as transcript:
            asyncio.run(asyncio.wait_for(probe(home, binary.resolve(), transcript, coteditor), 90))
    except asyncio.TimeoutError:
        raise SystemExit("Codex probe timed out") from None
    except (RuntimeError, OSError) as error:
        raise SystemExit(str(error)) from None
    finally:
        # The test-mode server keeps its receipts here. They hold only the synthetic items.
        shutil.rmtree(Path.home() / "Library/Application Support/MaccyTesting", ignore_errors=True)
