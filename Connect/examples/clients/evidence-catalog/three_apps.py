#!/usr/bin/env python3
"""One Codex entry, three apps, one open session: Timesheet, Maccy and the CotEditor host.

usage: three_apps.py <ergon> <Timesheet binary> <Maccy binary> <CotEditor host binary> <evidence dir>

Runs a real `codex app-server` (Codex 0.172, no model turn) whose config has one MCP entry,
`ergon catalog mcp`, and `features.mcp_tool_list_changed = true`, the Codex feature that
re-lists a server after `notifications/tools/list_changed`. Every app is added, allowed or
denied while the same Codex session stays open, and the config file is hashed before and after.

Ends with a write: Timesheet's `logMinutes` is allowed with --writes and called while the
Timesheet app is not open. Its `mcp` refuses the write because nobody can approve it, and the
timesheet file is checked to be untouched. No app window or approval panel is ever opened:
nothing here launches an app, only `<binary> mcp` stdio processes, which all exit at the end.

Everything runs in a new temporary home (CODEX_HOME, catalog, receipts, Application Support,
TMPDIR, so the apps' live sockets are inside it too). ~/.codex and ~/Library are not touched.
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
root = os.path.realpath(tempfile.mkdtemp(prefix="ergon-catalog-three-"))
codex_home = os.path.join(root, "codex")
os.makedirs(codex_home, mode=0o700)
ENV = {
    "HOME": root, "CFFIXED_USER_HOME": root, "TMPDIR": root, "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
    "CODEX_HOME": codex_home, "ERGON_CATALOG_DIR": os.path.join(root, "catalog"),
    "ERGON_RECEIPTS_DIR": os.path.join(root, "receipts"),
    "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
    "GIT_CEILING_DIRECTORIES": os.path.dirname(root),
}
CONFIG = f"""check_for_update_on_startup = false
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
features.mcp_tool_list_changed = true

# The only MCP entry. Adding, allowing or denying an app never changes this file.
[mcp_servers.ergon-catalog]
command = {json.dumps(ergon)}
args = ["catalog", "mcp"]
env_vars = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_CATALOG_DIR", "ERGON_RECEIPTS_DIR"]
startup_timeout_sec = 30
"""
config_path = os.path.join(codex_home, "config.toml")
with open(config_path, "w") as f:
    f.write(CONFIG)
APPS = os.path.commonpath([os.path.realpath(p) for p in (timesheet, maccy, coteditor)])


def scrub(text):
    for path, name in ((root, "$PROOF"), (APPS, "$APPS"), (os.path.dirname(os.path.realpath(ergon)), "$ERGON_BIN")):
        for form in sorted({path, path.removeprefix("/private")}, key=len, reverse=True):
            text = text.replace(form, name)
    return text


def digest(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


transcript = open(os.path.join(evidence, "three-apps-transcript.jsonl"), "w")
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


timesheet_file = os.path.join(root, "Library", "Application Support", "Timesheet", "entries.json")
run = {"codex": subprocess.run(["codex", "--version"], capture_output=True, text=True).stdout.strip(),
       "configSha256Before": digest(config_path)}
session = AppServer()
try:
    run["1_tools_empty_catalog"] = session.tools()
    cli("register", timesheet)
    cli("allow", "timesheet")
    settle()
    run["2_tools_after_timesheet"] = session.tools()
    run["2_timesheet"] = session.call("timesheet__hoursLogged", {"project": "Acme"})

    cli("register", maccy, "enable-testing")
    run["3_maccy_registered_not_allowed"] = session.call("maccy-testing__getClipboardItem", {"number": 1})
    cli("allow", "maccy-testing")
    settle()
    run["4_tools_after_maccy"] = session.tools()
    run["4_maccy"] = session.call("maccy-testing__getClipboardItem", {"number": 1})

    cli("register", "--server", "coteditor", coteditor)
    cli("allow", "coteditor", "--client", "codex")  # Codex sends clientInfo.name "codex-mcp-client".
    settle()
    run["5_tools_after_coteditor_for_codex"] = session.tools()
    run["5_coteditor_countWords"] = session.call("coteditor__countWords", {"text": "Bir iki üç dört"})
    run["5_coteditor_lineEndings"] = session.call("coteditor__inspectLineEndings", {"text": "a\r\nb\nc"})
    run["5_ergon_apps"] = session.call("ergon_apps", {})

    cli("deny", "coteditor", "--client", "codex")
    cli("allow", "coteditor", "--client", "claude")  # Visible to another client only.
    settle()
    run["6_tools_coteditor_for_claude_only"] = session.tools()
    run["6_coteditor_call_from_codex"] = session.call("coteditor__countWords", {"text": "x"})

    # A write with nobody to approve it. The Timesheet app is not open: no window, no panel.
    cli("allow", "timesheet", "--writes")
    settle()
    run["7_tools_after_writes_allowed"] = session.tools()
    run["7_write_without_approval"] = session.call("timesheet__logMinutes", {"project": "Acme", "minutes": 30})
    run["7_timesheet_file_written"] = os.path.exists(timesheet_file)
    run["7_hours_after_write"] = session.call("timesheet__hoursLogged", {"project": "Acme"})
    run["8_catalog_list_json"] = json.loads(cli("list", "--json"))
finally:
    session.close()

run["configSha256After"] = digest(config_path)
run["configUnchanged"] = run["configSha256Before"] == run["configSha256After"]
run["cli"] = steps
with open(os.path.join(evidence, "three-apps-config.toml"), "w") as f:
    f.write(scrub(CONFIG))
with open(os.path.join(evidence, "three-apps.json"), "w") as f:
    f.write(scrub(json.dumps(run, indent=2, ensure_ascii=False, sort_keys=True)) + "\n")
transcript.close()
shutil.rmtree(root)
print(scrub(json.dumps({k: v for k, v in run.items() if k not in ("cli", "8_catalog_list_json")}, indent=2, ensure_ascii=False)))
