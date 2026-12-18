#!/usr/bin/env python3
"""A minimal client of the Ergon catalog entry, using only the Python standard library.

It starts `ergon catalog mcp` over stdio, lists the apps it may use with `ergon_apps` and the
tools with `tools/list`, then calls the tools named on the command line and explains each
outcome by its error code. docs/clients.md describes the contract this follows.

usage:
  catalog_client.py [--ergon PATH] [--read TOOL ARGS_JSON]... [--write TOOL ARGS_JSON KEY]... [--json]

  --ergon   the ergon binary (default: ergon on PATH)
  --read    call a read, for example: --read timesheet__hoursLogged '{"project": "Acme"}'
  --write   call a write with an idempotency key, so a retry is the same operation. The app
            asks the user in its own window before anything runs.
  --json    print one JSON summary instead of text

Exit status: 0 when every call was answered (a refused write is an answer), 1 when the catalog
could not be started or stopped answering.
"""
import json
import queue
import subprocess
import sys
import threading

CLIENT_NAME = "ergon-catalog-client-example"
KEY_FIELD = "dev.ergon/idempotencyKey"
ERROR_FIELD = "dev.ergon/error"

# What a code means for the user. From docs/mcp.md "What a client can rely on" and
# docs/local-catalog.md "Error codes". Any other code is shown as it is.
MEANINGS = {
    "unknown_tool": "not allowed for this client, or not registered",
    "app_not_running": "the app is closed; ask the user to open it",
    "denied": "the user said no in the app",
    "approval_timeout": "nobody answered the prompt in the app",
    "write_pending": "another write is waiting for the user; retry after it is decided",
    "duplicate": "this write already ran; do not run it again",
    "unresolved": "an earlier run never recorded how it ended; check the app",
    "input_rejected": "the app refused these arguments",
    "launch_failed": "Ergon could not open the app",
    "launch_timeout": "the app did not become ready in time",
    "app_unreachable": "the app's server did not answer; check the app before retrying a write",
}


class Catalog:
    """One `ergon catalog mcp` process, spoken to as newline-delimited JSON-RPC."""

    def __init__(self, ergon, timeout=60):
        self.timeout = timeout
        self.proc = subprocess.Popen([ergon, "catalog", "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, text=True)
        self.lines = queue.Queue()
        self.list_changed = 0
        threading.Thread(target=self._read, daemon=True).start()
        self.next_id = 0
        reply = self.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                            "clientInfo": {"name": CLIENT_NAME, "version": "1"}})
        self.server = reply["result"]
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def _read(self):
        for line in self.proc.stdout:
            if line.strip():
                self.lines.put(json.loads(line))
        self.lines.put(None)

    def _send(self, frame):
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params):
        """The whole reply frame: it holds "result" or "error"."""
        self.next_id += 1
        self._send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params})
        while True:
            message = self.lines.get(timeout=self.timeout)
            if message is None:
                raise RuntimeError("ergon catalog mcp exited")
            if "id" not in message:
                # notifications/tools/list_changed: a long-lived client lists again here.
                if message.get("method") == "notifications/tools/list_changed":
                    self.list_changed += 1
                continue
            if message["id"] == self.next_id:
                return message

    def call(self, name, arguments, key=None):
        """A tool call, reduced to what a client acts on."""
        params = {"name": name, "arguments": arguments}
        if key:
            params["_meta"] = {KEY_FIELD: key}
        reply = self.request("tools/call", params)
        if "error" in reply:
            error = reply["error"]
            code = ((error.get("data") or {}).get(ERROR_FIELD) or {}).get("code")
            return {"tool": name, "ok": False, "code": code, "text": error.get("message", ""),
                    "meaning": MEANINGS.get(code, "protocol error")}
        result = reply["result"]
        text = " ".join(c.get("text", "") for c in result.get("content", []) if c.get("type") == "text")
        if result.get("isError"):
            code = ((result.get("_meta") or {}).get(ERROR_FIELD) or {}).get("code")
            return {"tool": name, "ok": False, "code": code, "text": text,
                    "meaning": MEANINGS.get(code, "the app refused; see its text")}
        structured = result.get("structuredContent")
        value = structured.get("value", structured) if isinstance(structured, dict) else text
        return {"tool": name, "ok": True, "value": value}

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()


def parse(argv):
    options = {"ergon": "ergon", "calls": [], "json": False}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if flag == "--ergon" and i + 1 < len(argv):
            options["ergon"] = argv[i + 1]
            i += 2
        elif flag == "--read" and i + 2 < len(argv):
            options["calls"].append(("read", argv[i + 1], json.loads(argv[i + 2]), None))
            i += 3
        elif flag == "--write" and i + 3 < len(argv):
            options["calls"].append(("write", argv[i + 1], json.loads(argv[i + 2]), argv[i + 3]))
            i += 4
        elif flag == "--json":
            options["json"] = True
            i += 1
        else:
            sys.exit(__doc__)
    return options


def run(options):
    catalog = Catalog(options["ergon"])
    summary = {"server": catalog.server.get("serverInfo", {}).get("name"), "calls": []}
    try:
        summary["apps"] = catalog.call("ergon_apps", {}).get("value", [])
        tools = catalog.request("tools/list", {})["result"]["tools"]
        summary["tools"] = [{"name": t["name"], "effect": "read" if (t.get("annotations") or {}).get("readOnlyHint") is True
                             else "write"} for t in tools]
        for kind, name, arguments, key in options["calls"]:
            summary["calls"].append({"kind": kind, **catalog.call(name, arguments, key)})
    finally:
        catalog.close()
    return summary


def show(summary):
    for app in summary["apps"]:
        state = "open" if app.get("running") else "closed"
        print(f"{app['id']} ({app['name']}, {state}): {app['tools']} tool(s), writes when closed: {app['writesWhenClosed']}")
    for tool in summary["tools"]:
        print(f"  {tool['name']}  {tool['effect']}")
    for call in summary["calls"]:
        if call["ok"]:
            print(f"{call['tool']}: {json.dumps(call['value'], ensure_ascii=False)}")
        else:
            print(f"{call['tool']}: refused, {call['code'] or 'no code'} ({call['meaning']}). {call['text']}")


def main(argv):
    options = parse(argv)
    try:
        summary = run(options)
    except (OSError, RuntimeError, queue.Empty, KeyError) as error:
        print(f"The catalog did not answer: {error!r}", file=sys.stderr)
        return 1
    if options["json"]:
        print(json.dumps(summary, ensure_ascii=False, sort_keys=True))
    else:
        show(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
