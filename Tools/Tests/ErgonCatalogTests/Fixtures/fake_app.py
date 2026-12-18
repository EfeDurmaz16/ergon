#!/usr/bin/env python3
"""A stand-in Ergon app server: `fake_app.py <log file> mcp`. Logs every request it receives."""
import json
import sys

log_path = sys.argv[1]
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
        reply(message_id, {"tools": TOOLS})
    elif method == "tools/call":
        name, arguments = message["params"]["name"], message["params"].get("arguments", {})
        if name == "echo":
            text = arguments.get("text", "")
            if len(text) > 5:  # The app's own policy.
                reply(message_id, {"isError": True, "content": [{"type": "text", "text": "text is too long"}]})
            else:
                reply(message_id, {"content": [{"type": "text", "text": text}],
                                   "structuredContent": {"value": text}})
        elif name == "save":
            reply(message_id, {"isError": True, "content": [{"type": "text", "text": "Write denied by host."}]})
        else:
            reply(message_id, error={"code": -32602, "message": "Unknown tool"})
    else:
        reply(message_id, error={"code": -32601, "message": "Method not found"})
