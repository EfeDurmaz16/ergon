#!/usr/bin/env python3
"""Stands in for `codex` in ErgonVerify tests: checks the isolated environment and config,
then speaks the app-server methods the verifier uses. It never runs the configured server.

The scenario is the first configured server argument:
  success      structured value true
  object       a fixed object
  write        the tool is not read-only
  late         the third call returns "true" (a string)
  failed       isError true
  error        JSON-RPC error that echoes the arguments
  disconnected the server failed to connect
  oldversion   reports an untested Codex version
"""
import json
import os
import re
import sys

home, codex_home = os.environ.get("HOME", ""), os.environ.get("CODEX_HOME", "")
allowed = {"HOME", "CODEX_HOME", "CFFIXED_USER_HOME", "TMPDIR", "GIT_CEILING_DIRECTORIES", "PATH",
           "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL", "__CF_USER_TEXT_ENCODING",
           # Added by the /usr/bin/python3 developer-tools shim, not by the verifier.
           "CPATH", "LIBRARY_PATH", "MANPATH", "SDKROOT", "LC_CTYPE"}
if (not codex_home.startswith(home + "/") or not set(os.environ) <= allowed
        or os.environ.get("HTTPS_PROXY") != "http://127.0.0.1:1"
        or os.environ.get("CFFIXED_USER_HOME") != home
        or not os.environ.get("ERGON_RECEIPTS_DIR", "").startswith(home + "/")
        or os.environ.get("ERGON_LOCAL") != "1"
        or os.path.realpath(os.getcwd()) != os.path.realpath(home)):
    sys.stderr.write("environment is not isolated: %s\n" % sorted(os.environ))
    sys.exit(1)
config = open(os.path.join(codex_home, "config.toml")).read()
if "[mcp_servers.ergon]" not in config or 'base_url = "http://127.0.0.1:1/v1"' not in config:
    sys.exit(1)
scenario = json.loads(re.search(r"^args = (.*)$", config, re.M).group(1))[0]

if sys.argv[1:] == ["--version"]:
    print("codex-cli 0.150.0" if scenario == "oldversion" else "codex-cli 0.172.0")
    sys.exit(0)
if sys.argv[1:] != ["app-server", "--stdio"]:
    sys.exit(2)
sys.stderr.write("fake codex app-server ready\n")
sys.stderr.flush()

ENTRY = {"title": "Swift", "pinned": False, "uses": 2, "tags": ["a"], "source": None}


def reply(value):
    sys.stdout.write(json.dumps(value) + "\n")
    sys.stdout.flush()


calls = 0
for line in sys.stdin:
    request = json.loads(line)
    method, rid, params = request.get("method"), request.get("id"), request.get("params") or {}
    if "jsonrpc" in request:
        sys.exit(3)
    if method == "initialize":
        reply({"id": rid, "result": {"userAgent": "fake", "codexHome": codex_home,
                                     "platformFamily": "unix", "platformOs": "macos"}})
    elif method == "initialized":
        continue
    elif method == "thread/start":
        if params.get("ephemeral") is not True or params.get("sandbox") != "read-only":
            sys.exit(4)
        reply({"method": "thread/started", "params": {}})
        reply({"id": rid, "result": {"thread": {"id": "local"}}})
    elif params.get("threadId") != "local":
        sys.exit(5)
    elif method == "mcpServerStatus/list":
        reply({"method": "mcpServer/startupStatus/updated", "params": {}})
        if scenario == "disconnected":
            data = [{"name": "ergon", "runtimeStatus": "failed", "tools": {}, "toolsError": "spawn failed",
                     "authStatus": "unsupported", "resources": [], "resourceTemplates": []}]
        else:
            tool = {"name": "version", "inputSchema": {"type": "object"},
                    "annotations": {"readOnlyHint": scenario != "write"}}
            data = [{"name": "ergon", "runtimeStatus": "connected", "tools": {"version": tool},
                     "authStatus": "unsupported", "resources": [], "resourceTemplates": []}]
        reply({"id": rid, "result": {"data": data}})
    elif method == "mcpServer/tool/call":
        if params.get("server") != "ergon" or params.get("tool") != "version":
            sys.exit(6)
        calls += 1
        if scenario == "error":
            reply({"id": rid, "error": {"code": -32000, "message": json.dumps(params.get("arguments"))}})
            continue
        value = ENTRY if scenario == "object" else ("true" if scenario == "late" and calls == 3 else True)
        reply({"id": rid, "result": {"content": [], "isError": scenario == "failed",
                                     "structuredContent": {"value": value}}})
    else:
        sys.exit(7)
