"""A tiny MCP stdio server that lists writes, for `verify --writes` tests. Synthetic data only.

argv[1] picks a scenario:
  closed      an Ergon app with its window closed: lists writes, refuses each with app_not_running
  runs        the write answers with a result although nobody approved
  asread      the write is annotated read-only
  norules     the write states no rules
  wrongrules  the strong write is served with a plain prompt
  extra       one more write than the manifest knows
  nocode      the refusal carries no error code
  live        the open app: first call denied, second approved, third a duplicate
  livenodup   as live, but the third call runs again
"""
import json
import os
import sys

scenario = sys.argv[1] if len(sys.argv) > 1 else "closed"
live = scenario.startswith("live")
home = os.environ.get("HOME", "")
if not live and (not os.path.basename(home.rstrip("/")).startswith("ergon-verify-") or os.environ.get("ERGON_LOCAL") != "1"):
    sys.stderr.write("not isolated: HOME=%s\n" % home)
    sys.exit(9)
if live and os.environ.get("ERGON_LOCAL") == "1":
    sys.stderr.write("live run must reach the app\n")
    sys.exit(9)

WRITE = {"readOnlyHint": False, "destructiveHint": True, "idempotentHint": False}


def write(name, approval, duplicates):
    rules = {"approval": approval, "duplicates": duplicates}
    if duplicates == "window":
        rules.update({"windowSeconds": 600, "clientKey": True})
    return {"name": name, "description": "A write.", "inputSchema": {"type": "object"}, "annotations": dict(WRITE),
            "_meta": {"dev.ergon/write": rules}}


TOOLS = [
    {"name": "peek", "description": "A read.", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
    write("save", "prompt", "window"),
    write("wipe", "deviceOwner", "exactlyOnce"),
    write("ping", "prompt", "repeatable"),
]
if scenario == "asread":
    TOOLS[1]["annotations"] = {"readOnlyHint": True}
elif scenario == "norules":
    del TOOLS[1]["_meta"]
elif scenario == "wrongrules":
    TOOLS[2] = write("wipe", "prompt", "exactlyOnce")
elif scenario == "extra":
    TOOLS.append(write("purge", "prompt", "window"))

calls = {}


def reply(message):
    message["jsonrpc"] = "2.0"
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def refusal(code, text):
    result = {"content": [{"type": "text", "text": text}], "isError": True}
    if code:
        result["_meta"] = {"dev.ergon/error": {"code": code}}
    return result


for line in sys.stdin:
    if not line.strip():
        continue
    request = json.loads(line)
    method, rid, params = request.get("method"), request.get("id"), request.get("params") or {}
    if method == "initialize":
        reply({"id": rid, "result": {"protocolVersion": params["protocolVersion"], "capabilities": {"tools": {}},
                                     "serverInfo": {"name": "fixture", "version": "1"}}})
    elif method == "tools/list":
        reply({"id": rid, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        name = params.get("name")
        ok = {"content": [{"type": "text", "text": "saved"}], "isError": False}
        if live:
            calls[name] = calls.get(name, 0) + 1
            n = calls[name]
            if n == 1:
                result = refusal("denied", "The user denied this.")
            elif n == 2 or name == "ping" or scenario == "livenodup":
                result = ok
            else:
                result = refusal("duplicate", "Already done.")
        elif scenario == "runs" and name == "save":
            result = ok
        elif scenario == "nocode" and name == "save":
            result = refusal(None, "Open the app.")
        else:
            result = refusal("app_not_running", "Open the app.")
        reply({"id": rid, "result": result})
    elif rid is not None:
        reply({"id": rid, "error": {"code": -32601, "message": "Unknown method."}})
