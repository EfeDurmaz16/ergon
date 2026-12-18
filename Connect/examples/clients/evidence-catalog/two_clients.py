#!/usr/bin/env python3
"""One catalog, two real clients: Codex and Claude Code, with per-client grants.

usage: two_clients.py <ergon> <Timesheet binary> <CotEditor host binary> <evidence dir>

Both clients start the same `ergon catalog mcp` through `catalog-tap.sh`, which copies what the
client sends to a file, so the `clientInfo.name` each client sends is on record.

- Codex: a real `codex app-server` (no model turn) in a temporary CODEX_HOME, as in three_apps.py.
- Claude Code: `claude -p` with the user's subscription login, an MCP config file written here,
  `--strict-mcp-config` (no other MCP server is loaded), `--setting-sources project` from an empty
  directory (no user settings, hooks or plugins) and `--no-session-persistence`. Two short model
  turns run on the `haiku` model. Nothing is added to ~/.claude.json by this script; it checks
  that the MCP servers recorded there are the same before and after.

Timesheet is allowed for any client. The CotEditor host is allowed for codex only, then also for
claude-code (the name `ergon connect claude-code` uses), then denied for codex. Only `<binary> mcp`
and plain stdio processes run; no app window or approval UI opens. The catalog, receipts, HOME and
TMPDIR of the catalog are in a temporary root.
"""
import hashlib
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ergon, timesheet, coteditor, evidence = sys.argv[1:5]
here = os.path.dirname(os.path.realpath(__file__))
os.makedirs(evidence, exist_ok=True)
root = os.path.realpath(tempfile.mkdtemp(prefix="ergon-two-clients-"))
codex_home = os.path.join(root, "codex")
claude_cwd = os.path.join(root, "claude-cwd")
os.makedirs(codex_home, mode=0o700)
os.makedirs(claude_cwd)
tap = os.path.join(root, "tap.jsonl")
CATALOG_ENV = {
    "HOME": root, "CFFIXED_USER_HOME": root, "TMPDIR": root, "ERGON_CATALOG_DIR": os.path.join(root, "catalog"),
    "ERGON_RECEIPTS_DIR": os.path.join(root, "receipts"), "ERGON": ergon, "ERGON_TAP": tap,
}
ENV = {
    **CATALOG_ENV, "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "CODEX_HOME": codex_home,
    "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
    "GIT_CEILING_DIRECTORIES": os.path.dirname(root),
}
TAP_SCRIPT = os.path.join(here, "catalog-tap.sh")
CODEX_CONFIG = f"""check_for_update_on_startup = false
cli_auth_credentials_store = "file"
mcp_oauth_credentials_store = "file"
analytics.enabled = false
chatgpt_base_url = "http://127.0.0.1:1"
model_provider = "offline"
model_providers.offline.name = "Offline"
model_providers.offline.base_url = "http://127.0.0.1:1/v1"
model_providers.offline.supports_websockets = false
features.apps = false
features.shell_tool = false
features.plugins = false
features.hooks = false
features.mcp_lazy_stdio_startup = false
# Optional and under development in Codex 0.172: re-list after tools/list_changed.
features.mcp_tool_list_changed = true

[mcp_servers.ergon-catalog]
command = {json.dumps(TAP_SCRIPT)}
env_vars = {json.dumps(sorted(CATALOG_ENV))}
startup_timeout_sec = 30
"""
config_path = os.path.join(codex_home, "config.toml")
with open(config_path, "w") as f:
    f.write(CODEX_CONFIG)
CLAUDE_CONFIG = {"mcpServers": {"ergon": {"type": "stdio", "command": TAP_SCRIPT, "args": [], "env": CATALOG_ENV}}}
claude_config_path = os.path.join(root, "claude-mcp.json")
with open(claude_config_path, "w") as f:
    json.dump(CLAUDE_CONFIG, f, indent=2)
APPS = os.path.commonpath([os.path.realpath(p) for p in (timesheet, coteditor)])


def scrub(text):
    pairs = ((root, "$PROOF"), (APPS, "$APPS"), (os.path.dirname(os.path.realpath(ergon)), "$ERGON_BIN"),
             (os.path.dirname(os.path.abspath(ergon)), "$ERGON_BIN"),
             (here, "$EVIDENCE"), (os.path.expanduser("~"), "~"))
    for path, name in pairs:
        for form in sorted({path, path.removeprefix("/private")}, key=len, reverse=True):
            text = text.replace(form, name)
    return text


def digest(data):
    return hashlib.sha256(data).hexdigest()


def claude_mcp_snapshot():
    """The MCP servers ~/.claude.json records: user-level, and per project."""
    path = os.path.expanduser("~/.claude.json")
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {"present": False}
    projects = {k: v.get("mcpServers") for k, v in (data.get("projects") or {}).items() if v.get("mcpServers")}
    return {"present": True, "userMcpServers": digest(json.dumps(data.get("mcpServers"), sort_keys=True).encode()),
            "projectMcpServers": digest(json.dumps(projects, sort_keys=True).encode()),
            "ergonServerAnywhere": "catalog-tap.sh" in json.dumps(data)}


def real_codex_config():
    try:
        with open(os.path.expanduser("~/.codex/config.toml"), "rb") as f:
            return digest(f.read())
    except OSError:
        return None


transcript = open(os.path.join(evidence, "two-clients-transcript.jsonl"), "w")
steps = []


def record(kind, **fields):
    transcript.write(scrub(json.dumps({"kind": kind, **fields}, ensure_ascii=False, sort_keys=True)) + "\n")
    transcript.flush()


def cli(*args):
    done = subprocess.run([ergon, "catalog", *args], env=ENV, capture_output=True, text=True, timeout=60)
    record("cli", command=["ergon", "catalog", *args], status=done.returncode, stdout=scrub(done.stdout))
    steps.append(scrub(" ".join(["ergon", "catalog", *args])))
    if done.returncode != 0:
        sys.exit(f"ergon catalog {' '.join(args)} failed: {done.stderr}")
    return done.stdout


class Codex:
    def __init__(self):
        self.proc = subprocess.Popen(["codex", "app-server", "--stdio"], cwd=root, env=ENV, text=True,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.lines = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.next_id = 0
        self.request("initialize", {"clientInfo": {"name": "ergon_two_clients_proof", "version": "1"},
                                    "capabilities": {"experimentalApi": True}})
        self.send({"method": "initialized", "params": {}})
        self.thread = self.request("thread/start", {"ephemeral": True, "cwd": root, "sandbox": "read-only",
                                                    "baseInstructions": "Catalog proof only."})["thread"]["id"]

    def _read(self):
        for line in self.proc.stdout:
            if line.strip():
                self.lines.put(json.loads(line))
        self.lines.put(None)

    def send(self, frame):
        record("codex-send", frame=frame)
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params, timeout=60):
        self.next_id += 1
        self.send({"id": self.next_id, "method": method, "params": params})
        deadline = time.time() + timeout
        while True:
            message = self.lines.get(timeout=max(0.1, deadline - time.time()))
            if message is None:
                sys.exit("codex exited")
            record("codex-receive", frame=message)
            if message.get("id") == self.next_id and "method" not in message:
                return {"error": message["error"]} if "error" in message else message["result"]

    def tools(self):
        result = self.request("mcpServerStatus/list", {"threadId": self.thread, "serverName": "ergon-catalog"})
        return sorted((result["data"][0].get("tools") or {}).keys())

    def call(self, tool, arguments):
        result = self.request("mcpServer/tool/call", {"threadId": self.thread, "server": "ergon-catalog",
                                                      "tool": tool, "arguments": arguments})
        if "error" in result:
            return {"error": result["error"]}
        return {"isError": bool(result.get("isError")), "value": (result.get("structuredContent") or {}).get("value"),
                "text": [c.get("text") for c in result.get("content", []) if c.get("type") == "text"]}

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()


def claude(label, prompt, allowed, turns="3"):
    """One `claude -p` run: the ergon tools Claude Code loaded, its tool calls and their results."""
    command = ["claude", "-p", prompt, "--model", "haiku", "--mcp-config", claude_config_path, "--strict-mcp-config",
               "--setting-sources", "project", "--no-session-persistence", "--output-format", "stream-json",
               "--verbose", "--max-turns", turns]
    if allowed:
        command += ["--allowedTools", *allowed]
    env = {k: v for k, v in os.environ.items() if not k.startswith("ERGON")}
    done = subprocess.run(command, cwd=claude_cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, timeout=240)
    events = [json.loads(line) for line in done.stdout.splitlines() if line.strip().startswith("{")]
    with open(os.path.join(evidence, f"claude-{label}.jsonl"), "w") as f:
        for event in events:
            if event.get("type") in ("system", "assistant", "user", "result"):
                f.write(scrub(json.dumps(event, ensure_ascii=False, sort_keys=True)) + "\n")
    init = next((e for e in events if e.get("type") == "system" and e.get("subtype") == "init"), {})
    calls, results = [], []
    for event in events:
        for block in (event.get("message") or {}).get("content") or []:
            if isinstance(block, dict) and block.get("type") == "tool_use":
                calls.append({"name": block["name"], "input": block.get("input")})
            if isinstance(block, dict) and block.get("type") == "tool_result":
                content = block.get("content")
                texts = [c.get("text") for c in content if isinstance(c, dict)] if isinstance(content, list) else [content]
                results.append({"isError": bool(block.get("is_error")), "text": texts})
    final = next((e for e in events if e.get("type") == "result"), {})
    return {"status": done.returncode, "mcpServers": init.get("mcp_servers"),
            "ergonTools": sorted(t for t in init.get("tools", []) if t.startswith("mcp__ergon__")),
            "toolCalls": calls, "toolResults": results, "result": final.get("result"), "isError": final.get("is_error")}


def client_names():
    names = []
    with open(tap) as f:
        for line in f:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if message.get("method") == "initialize":
                info = message.get("params", {}).get("clientInfo", {})
                names.append({"name": info.get("name"), "version": info.get("version")})
    return names


def settle():
    time.sleep(2.5)  # The catalog checks for changes every second.


run = {"codex": subprocess.run(["codex", "--version"], capture_output=True, text=True).stdout.strip(),
       "claude": subprocess.run(["claude", "--version"], capture_output=True, text=True).stdout.strip(),
       "codexConfigBefore": digest(open(config_path, "rb").read()), "realCodexConfigBefore": real_codex_config(),
       "claudeJsonBefore": claude_mcp_snapshot()}
cli("register", timesheet)
cli("allow", "timesheet")
cli("register", "--server", "coteditor", coteditor)
cli("allow", "coteditor", "--client", "codex")
codex = Codex()
try:
    run["1_codex_tools"] = codex.tools()
    run["1_codex_countWords"] = codex.call("coteditor__countWords", {"text": "Bir iki üç dört"})
    run["1_claude"] = claude(
        "1-codex-only",
        "Call the ergon_apps tool once. Then answer with only the ids of the apps it returned, comma separated.",
        ["mcp__ergon__ergon_apps"])

    cli("allow", "coteditor", "--client", "claude-code")
    settle()
    run["2_codex_tools"] = codex.tools()
    run["2_claude"] = claude(
        "2-claude-allowed",
        "Call the coteditor__countWords tool once with the text \"Bir iki üç dört\". Answer with only its result.",
        ["mcp__ergon__ergon_apps", "mcp__ergon__coteditor__countWords"])

    cli("deny", "coteditor", "--client", "codex")
    settle()
    run["3_codex_tools"] = codex.tools()
    run["3_codex_countWords"] = codex.call("coteditor__countWords", {"text": "x"})
    run["4_catalog_list_json"] = json.loads(cli("list", "--json"))
finally:
    codex.close()

run["clientNames"] = client_names()
run["codexConfigUnchanged"] = run["codexConfigBefore"] == digest(open(config_path, "rb").read())
run["realCodexConfigUnchanged"] = run["realCodexConfigBefore"] == real_codex_config()
run["claudeJsonAfter"] = claude_mcp_snapshot()
run["claudeJsonMcpUnchanged"] = (
    run["claudeJsonBefore"].get("userMcpServers") == run["claudeJsonAfter"].get("userMcpServers")
    and run["claudeJsonBefore"].get("projectMcpServers") == run["claudeJsonAfter"].get("projectMcpServers"))
run["cli"] = steps
with open(os.path.join(evidence, "two-clients-codex-config.toml"), "w") as f:
    f.write(scrub(CODEX_CONFIG))
with open(os.path.join(evidence, "two-clients-claude-mcp.json"), "w") as f:
    f.write(scrub(json.dumps(CLAUDE_CONFIG, indent=2)) + "\n")
with open(os.path.join(evidence, "two-clients.json"), "w") as f:
    f.write(scrub(json.dumps(run, indent=2, ensure_ascii=False, sort_keys=True)) + "\n")
transcript.close()
shutil.rmtree(root)
print(scrub(json.dumps({k: v for k, v in run.items() if k not in ("cli", "4_catalog_list_json")}, indent=2,
                       ensure_ascii=False)))
