#!/usr/bin/env python3
"""A stand-in Ergon app server: `fake_app.py <log file> mcp`. Logs every request it receives."""
import json
import os
import stat
import sys

log_path = sys.argv[1]
# Like an Ergon app's `mcp`: decide once at start whether the app is open, by its live socket.
SOCKET = os.environ.get("FAKE_APP_SOCKET")
APP_OPEN = SOCKET is not None and os.path.exists(SOCKET) and stat.S_ISSOCK(os.stat(SOCKET).st_mode)
# Lifecycle switches, files in $FAKE_APP_STATE: `crash` makes the next call or read exit without a reply
# (the app quit mid-session); `echo-write` makes `echo` a write (a new version changed its effect).
STATE = os.environ.get("FAKE_APP_STATE")


def switch(name):
    return STATE is not None and os.path.exists(os.path.join(STATE, name))


# Like an Ergon app with `about:` set: one resource, ergon://fake/about. Unset, no resources.
ABOUT = os.environ.get("FAKE_APP_ABOUT")
ABOUT_URI = "ergon://fake/about"

TOOLS = [
    {"name": "echo", "description": "Echo text", "annotations": {"readOnlyHint": True},
     "inputSchema": {"type": "object", "properties": {"text": {"type": "string", "maxLength": 5}},
                     "required": ["text"], "additionalProperties": False}},
    {"name": "save", "description": "Save text",
     "annotations": {"readOnlyHint": False, "destructiveHint": True},
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
    {"name": "extra", "description": "Not allowed", "annotations": {"readOnlyHint": True},
     "inputSchema": {"type": "object", "properties": {}}},
]


def reply(message_id, result=None, error=None):
    frame = {"jsonrpc": "2.0", "id": message_id}
    if error is not None:
        frame["error"] = error
    else:
        frame["result"] = result
    sys.stdout.write(json.dumps(frame) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    message = json.loads(line)
    with open(log_path, "a") as log:
        log.write(json.dumps(message, sort_keys=True) + "\n")
    method, message_id = message.get("method"), message.get("id")
    if message_id is None:
        continue
    if method == "initialize":
        reply(message_id, {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}},
                           "serverInfo": {"name": "fake", "version": "1"}})
    elif method == "tools/list":
        tools = json.loads(json.dumps(TOOLS))
        if switch("echo-write"):
            tools[0]["annotations"]["readOnlyHint"] = False
        reply(message_id, {"tools": tools})
    elif method in ("tools/call", "resources/read") and switch("crash"):
        os._exit(1)
    elif method == "resources/list" and ABOUT is not None:
        reply(message_id, {"resources": [{"uri": ABOUT_URI, "name": "about", "title": "About Fake",
                                          "description": "What Fake is.", "mimeType": "text/markdown"}]})
    elif method == "resources/read" and ABOUT is not None:
        if message["params"].get("uri") == ABOUT_URI:
            # Like an Ergon app's page: the summary, then every action the app exposes, the
            # catalog's ungranted ones included. The log path tells two copies apart.
            actions = "".join("- `%s`: %s\n" % (tool["name"], tool["description"]) for tool in TOOLS)
            text = "# Fake\n\n" + ABOUT + "\n\n## What an agent can do\n\n" + actions + "\nlog: " + log_path
            reply(message_id, {"contents": [{"uri": ABOUT_URI, "mimeType": "text/markdown", "text": text}]})
        else:
            reply(message_id, error={"code": -32002, "message": "Resource not found"})
    elif method == "tools/call":
        name, arguments = message["params"]["name"], message["params"].get("arguments", {})
        if name == "echo":
            text = arguments.get("text", "")
            if len(text) > 5:  # The app's own policy.
                reply(message_id, {"isError": True, "content": [{"type": "text", "text": "text is too long"}]})
            else:
                reply(message_id, {"content": [{"type": "text", "text": text}],
                                   "structuredContent": {"value": text}})
        elif name == "save" and SOCKET is None:
            reply(message_id, {"isError": True, "content": [{"type": "text", "text": "Write denied by host."}]})
        elif name == "save" and APP_OPEN:
            reply(message_id, {"content": [{"type": "text", "text": "saved"}]})
        elif name == "save":
            reply(message_id, {"isError": True, "content": [{"type": "text", "text": "Fake is not running."}],
                               "_meta": {"dev.ergon/error": {"code": "app_not_running"}}})
        else:
            reply(message_id, error={"code": -32602, "message": "Unknown tool"})
    else:
        reply(message_id, error={"code": -32601, "message": "Method not found"})
