"""One client reaching the Timesheet copy through `ergon catalog mcp`.

  live-catalog.py <ergon> closed   the app is closed: the write is listed with its rules and refused
  live-catalog.py <ergon> live     the app is open: a person approves one write, its retry is a duplicate

Started by live-write-check.sh, which sets ERGON_CATALOG_DIR to a temporary catalog. Prints one
line per check and exits 1 on the first one that fails.
"""
import json
import subprocess
import sys

ergon, mode = sys.argv[1], sys.argv[2]
process = subprocess.Popen([ergon, "catalog", "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
next_id = 0


def fail(message):
    print("FAILED  " + message)
    sys.exit(1)


def check(label, condition, got):
    if not condition:
        fail("%s (got %s)" % (label, got))
    print("ok      " + label)


def send(message):
    process.stdin.write(json.dumps(message) + "\n")
    process.stdin.flush()


def request(method, params):
    global next_id
    next_id += 1
    send({"jsonrpc": "2.0", "id": next_id, "method": method, "params": params})
    while True:
        line = process.stdout.readline()
        if not line:
            fail("the catalog closed during " + method)
        reply = json.loads(line)
        if reply.get("id") == next_id:
            if "error" in reply:
                fail("%s returned %s" % (method, reply["error"]))
            return reply["result"]


def call(tool, arguments, key=None):
    params = {"name": tool, "arguments": arguments}
    if key:
        params["_meta"] = {"dev.ergon/idempotencyKey": key}
    result = request("tools/call", params)
    text = "".join(item.get("text", "") for item in result.get("content", []))
    return {"error": result.get("isError", False), "code": result.get("_meta", {}).get("dev.ergon/error", {}).get("code"),
            "text": text}


request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "Codex", "version": "1"}})
send({"jsonrpc": "2.0", "method": "notifications/initialized"})
tools = {tool["name"]: tool for tool in request("tools/list", {})["tools"]}
write = tools.get("timesheet__logWork", {})
check("the catalog lists the app's write as a write", write.get("annotations", {}).get("readOnlyHint") is False, sorted(tools))
rules = write.get("_meta", {}).get("dev.ergon/write", {})
check("the write's rules pass through the catalog", rules.get("approval") == "prompt" and rules.get("clientKey") is True, rules)

if mode == "closed":
    refused = call("timesheet__logWork", {"project": "Acme", "minutes": 15})
    check("with the app closed the write is refused with app_not_running", refused["code"] == "app_not_running", refused)
else:
    print('\nA sheet will say that an AI client that calls itself "Codex via Ergon catalog" wants to run logWork.')
    print("Press Approve.\n")
    ran = call("timesheet__logWork", {"project": "Acme", "minutes": 15}, key="live-check-1")
    check("the approved write ran through the catalog and returned the new total", not ran["error"] and ran["text"] == "320", ran)
    again = call("timesheet__logWork", {"project": "Acme", "minutes": 15}, key="live-check-1")
    check("the same key again is a duplicate, with no new sheet", again["code"] == "duplicate", again)

process.stdin.close()
process.wait(timeout=10)
