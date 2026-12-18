"""A tiny MCP stdio server for ErgonVerify tests. Synthetic data only.

argv[1] picks a scenario:
  ok     answer normally
  crash  write a diagnostic to stderr and exit before answering initialize
  slow   never answer tools/call
"""
import json
import os
import sys

scenario = sys.argv[1] if len(sys.argv) > 1 else "ok"
home = os.environ.get("HOME", "")
# The verifier must launch the server in an isolated temporary home, as its cwd.
# Foundation reads CFFIXED_USER_HOME for ~/Library, and an Ergon app writes receipts to
# ERGON_RECEIPTS_DIR, so both must point inside that home too. ERGON_LOCAL=1 keeps a live-socket
# app from relaying to the user's running copy.
if (not os.path.basename(home.rstrip("/")).startswith("ergon-verify-") or os.path.realpath(os.getcwd()) != os.path.realpath(home)
        or os.environ.get("CFFIXED_USER_HOME") != home
        or not os.environ.get("ERGON_RECEIPTS_DIR", "").startswith(home + "/")
        or os.environ.get("ERGON_LOCAL") != "1"):
    sys.stderr.write("not isolated: HOME=%s cwd=%s\n" % (home, os.getcwd()))
    sys.exit(9)

if scenario == "crash":
    sys.stderr.write("starting fixture server\n")
    sys.stderr.write("boom: missing sample configuration\n")
    sys.stderr.flush()
    sys.exit(3)

READ = {"readOnlyHint": True}
TOOLS = [
    {"name": "echo", "description": "Returns arguments.value.", "inputSchema": {"type": "object"}, "annotations": READ},
    {"name": "entry", "description": "Returns a fixed object.", "inputSchema": {"type": "object"}, "annotations": READ},
    {"name": "textOnly", "description": "Returns text without structured content.", "inputSchema": {"type": "object"}, "annotations": READ},
    {"name": "fails", "description": "Always returns isError.", "inputSchema": {"type": "object"}, "annotations": READ},
    {"name": "write", "description": "Declares a write.", "inputSchema": {"type": "object"},
     "annotations": {"readOnlyHint": False, "destructiveHint": True}},
]
ENTRY = {"title": "Swift", "pinned": False, "uses": 2, "tags": ["a"], "source": None}
initialized = False


def reply(message):
    message["jsonrpc"] = "2.0"
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    if not line.strip():
        continue
    request = json.loads(line)
    if request.get("jsonrpc") != "2.0":
        sys.exit(4)
    method, rid, params = request.get("method"), request.get("id"), request.get("params") or {}
    if method == "initialize":
        reply({"id": rid, "result": {"protocolVersion": params["protocolVersion"], "capabilities": {"tools": {}},
                                     "serverInfo": {"name": "fixture", "version": "1"}}})
    elif method == "notifications/initialized":
        initialized = True
        # A notification the client must skip.
        reply({"method": "notifications/message", "params": {"level": "info", "data": "ready"}})
    elif not initialized:
        reply({"id": rid, "error": {"code": -32002, "message": "Server not initialized"}})
    elif method == "tools/list":
        if "cursor" not in params:
            reply({"id": rid, "result": {"tools": TOOLS[:2], "nextCursor": "page2"}})
        else:
            reply({"id": rid, "result": {"tools": TOOLS[2:]}})
    elif method == "tools/call":
        name, arguments = params["name"], params.get("arguments", {})
        if scenario == "slow":
            continue
        if name == "echo":
            value = arguments.get("value")
            reply({"id": rid, "result": {"content": [{"type": "text", "text": json.dumps(value)}],
                                         "structuredContent": {"value": value}}})
        elif name == "entry":
            reply({"id": rid, "result": {"content": [{"type": "text", "text": json.dumps(ENTRY)}],
                                         "structuredContent": {"value": ENTRY}}})
        elif name == "textOnly":
            reply({"id": rid, "result": {"content": [{"type": "text", "text": "Design Review at 10:00"}]}})
        elif name == "fails":
            reply({"id": rid, "result": {"content": [{"type": "text", "text": "failed"}], "isError": True}})
        else:
            reply({"id": rid, "error": {"code": -32602, "message": "Unknown tool"}})
    else:
        reply({"id": rid, "error": {"code": -32601, "message": "Method not found"}})
