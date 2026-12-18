#!/usr/bin/env python3
"""Lazy exposure in a real Codex: three apps, few tools listed until the session asks.

usage: lazy_codex.py <ergon> <Timesheet binary> <Maccy binary> <CotEditor host binary> <evidence dir>

Runs a real `codex app-server` (Codex 0.172, no model turn) whose only MCP entry is
`ergon catalog mcp --lazy`. Session A has `features.mcp_tool_list_changed = true`; session B,
started after it with the same entry and the feature off, shows what Codex does without it.
Reads only: no write is allowed, so no app is asked to approve anything. Nothing launches an
app, only `<binary> mcp` stdio processes, which all exit at the end.

Everything runs in a new temporary home (CODEX_HOME, catalog, receipts, Application Support,
TMPDIR). ~/.codex and ~/Library are not touched; the config is hashed before and after each session.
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

ergon, timesheet, maccy, coteditor, evidence = sys.argv[1:6]
os.makedirs(evidence, exist_ok=True)
root = os.path.realpath(tempfile.mkdtemp(prefix="ergon-catalog-lazy-"))
codex_home = os.path.join(root, "codex")
os.makedirs(codex_home, mode=0o700)
ENV = {
    "HOME": root, "CFFIXED_USER_HOME": root, "TMPDIR": root, "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
    "CODEX_HOME": codex_home, "ERGON_CATALOG_DIR": os.path.join(root, "catalog"),
    "ERGON_RECEIPTS_DIR": os.path.join(root, "receipts"),
    "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
    "GIT_CEILING_DIRECTORIES": os.path.dirname(root),
}
def config(list_changed):
    return f"""check_for_update_on_startup = false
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
# Under development in Codex 0.172 and off by default: re-list after tools/list_changed.
features.mcp_tool_list_changed = {"true" if list_changed else "false"}

# The only MCP entry. --lazy: list ergon_apps, ergon_search and ergon_activate until apps are activated.
[mcp_servers.ergon-catalog]
command = {json.dumps(ergon)}
args = ["catalog", "mcp", "--lazy"]
env_vars = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_CATALOG_DIR", "ERGON_RECEIPTS_DIR"]
startup_timeout_sec = 30
"""
config_path = os.path.join(codex_home, "config.toml")
APPS = os.path.commonpath([os.path.realpath(p) for p in (timesheet, maccy, coteditor)])


def scrub(text):
    for path, name in ((root, "$PROOF"), (APPS, "$APPS"), (os.path.dirname(os.path.realpath(ergon)), "$ERGON_BIN")):
        for form in sorted({path, path.removeprefix("/private")}, key=len, reverse=True):
            text = text.replace(form, name)
    return text


def digest(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


transcript = open(os.path.join(evidence, "lazy-transcript.jsonl"), "w")
steps = []


def record(kind, **fields):
    transcript.write(scrub(json.dumps({"kind": kind, **fields}, ensure_ascii=False, sort_keys=True)) + "\n")
    transcript.flush()


def cli(*args):
    done = subprocess.run([ergon, "catalog", *args], env=ENV, capture_output=True, text=True, timeout=60)
    out = scrub(done.stdout)
    record("cli", command=["ergon", "catalog", *args], status=done.returncode, stdout=out)
    steps.append({"step": len(steps) + 1, "cli": scrub(" ".join(["ergon", "catalog", *args])), "status": done.returncode})
    if done.returncode != 0:
        sys.exit(f"ergon catalog {' '.join(args)} failed: {done.stderr}")
    return out


class AppServer:
    def __init__(self):
        self.proc = subprocess.Popen(["codex", "app-server", "--stdio"], cwd=root, env=ENV, text=True,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.lines = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.next_id = 0
        self.request("initialize", {"clientInfo": {"name": "ergon_catalog_proof", "version": "1"},
                                    "capabilities": {"experimentalApi": True}})
        self.notify("initialized")
        self.thread = self.request("thread/start", {"ephemeral": True, "cwd": root, "sandbox": "read-only",
                                                    "baseInstructions": "Local catalog proof only."})["thread"]["id"]

    def _read(self):
        for line in self.proc.stdout:
            if line.strip():
                self.lines.put(json.loads(line))
        self.lines.put(None)

    def notify(self, method):
        frame = {"method": method, "params": {}}
        record("send", frame=frame)
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params, timeout=60):
        self.next_id += 1
        frame = {"id": self.next_id, "method": method, "params": params}
        record("send", frame=frame)
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()
        deadline = time.time() + timeout
        while True:
            message = self.lines.get(timeout=max(0.1, deadline - time.time()))
            if message is None:
                sys.exit("codex exited")
            record("receive", frame=message)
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


def settle():
    time.sleep(2.5)  # The catalog checks for changes every second.


run = {"codex": subprocess.run(["codex", "--version"], capture_output=True, text=True).stdout.strip()}
cli("register", timesheet)
cli("register", maccy, "enable-testing")
cli("register", "--server", "coteditor", coteditor)
for app in ("timesheet", "maccy-testing", "coteditor"):
    cli("allow", app)  # Reads only: nothing can ask for an approval.

with open(config_path, "w") as f:
    f.write(config(True))
run["A_configSha256Before"] = digest(config_path)
session = AppServer()
try:
    run["A1_tools_at_start"] = session.tools()
    run["A2_search_count_words"] = session.call("ergon_search", {"query": "count words"})
    run["A3_search_clipboard"] = session.call("ergon_search", {"query": "clipboard item"})
    run["A4_activate_coteditor"] = session.call("ergon_activate", {"apps": ["coteditor"]})
    settle()
    run["A4_tools_after_activate"] = session.tools()
    run["A5_countWords"] = session.call("coteditor__countWords", {"text": "Bir iki üç dört"})
    # Not activated: a granted tool called by name still runs, and activates its app.
    run["A6_hoursLogged_by_name"] = session.call("timesheet__hoursLogged", {"project": "Acme"})
    settle()
    run["A6_tools_after_call_by_name"] = session.tools()
    run["A7_activate_unknown"] = session.call("ergon_activate", {"apps": ["nobody"]})
    run["A8_ergon_apps"] = session.call("ergon_apps", {})
finally:
    session.close()
run["A_configUnchanged"] = digest(config_path) == run["A_configSha256Before"]

with open(config_path, "w") as f:
    f.write(config(False))
run["B_configSha256Before"] = digest(config_path)
session = AppServer()
try:
    run["B1_tools_at_start"] = session.tools()
    run["B2_activate_maccy"] = session.call("ergon_activate", {"apps": ["maccy-testing"]})
    settle()
    run["B2_tools_after_activate"] = session.tools()
    run["B3_getClipboardItem_by_name"] = session.call("maccy-testing__getClipboardItem", {"number": 1})
finally:
    session.close()
run["B_configUnchanged"] = digest(config_path) == run["B_configSha256Before"]
run["cli"] = steps
with open(os.path.join(evidence, "lazy-config.toml"), "w") as f:
    f.write(scrub(config(True)))
with open(os.path.join(evidence, "lazy.json"), "w") as f:
    f.write(scrub(json.dumps(run, indent=2, ensure_ascii=False, sort_keys=True)) + "\n")
transcript.close()
shutil.rmtree(root)
print(scrub(json.dumps({k: v for k, v in run.items() if k != "cli"}, indent=2, ensure_ascii=False)))
