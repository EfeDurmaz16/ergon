#!/usr/bin/env python3
"""One Codex entry, two Ergon apps: proves the local catalog with a real `codex app-server`.

usage: run.py <ergon> <Timesheet binary> <Maccy binary> <evidence dir> [--list-changed]

--list-changed turns on Codex's `features.mcp_tool_list_changed` (under development and off by
default in 0.172), which makes Codex re-list a server after `notifications/tools/list_changed`.

Everything runs in a new temporary home: CODEX_HOME, the Ergon catalog, receipts and the apps'
Application Support. ~/.codex and ~/Library are never read or written. No model turn runs: the
Codex config points its model provider at 127.0.0.1:1, like `ergon verify`.

Steps: write one Codex config with only `ergon catalog mcp`; register and allow Timesheet; in
Codex session A list and call a Timesheet tool; register Maccy (not allowed yet) and show the
call is refused; allow Maccy; in session A list again and call the Maccy tool; in a new
session B list and call both. The config file is hashed before and after.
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

ergon, timesheet, maccy, evidence = sys.argv[1:5]
list_changed = "--list-changed" in sys.argv[5:]
os.makedirs(evidence, exist_ok=True)
root = os.path.realpath(tempfile.mkdtemp(prefix="ergon-catalog-proof-"))
codex_home = os.path.join(root, "codex")
catalog = os.path.join(root, "catalog")
receipts = os.path.join(root, "receipts")
os.makedirs(codex_home, mode=0o700)

ENV = {
    "HOME": root, "CFFIXED_USER_HOME": root, "TMPDIR": root, "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
    "CODEX_HOME": codex_home, "ERGON_CATALOG_DIR": catalog, "ERGON_RECEIPTS_DIR": receipts, "ERGON_LOCAL": "1",
    "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1", "NO_PROXY": "127.0.0.1",
    "GIT_CEILING_DIRECTORIES": os.path.dirname(root),
}


def toml(value):
    return json.dumps(value)  # A JSON string is a valid TOML basic string for these paths.


LIST_CHANGED = "features.mcp_tool_list_changed = true\n" if list_changed else ""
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
{LIST_CHANGED}
# The only MCP entry. Adding an app never changes this file.
[mcp_servers.ergon-catalog]
command = {toml(ergon)}
args = ["catalog", "mcp"]
env_vars = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_CATALOG_DIR", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL"]
startup_timeout_sec = 30
"""
config_path = os.path.join(codex_home, "config.toml")
with open(config_path, "w") as f:
    f.write(CONFIG)


def digest(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


APPS = os.path.commonpath([os.path.realpath(timesheet), os.path.realpath(maccy)])


def scrub(text):
    """Machine paths become $PROOF, $APPS and $ERGON_BIN, with or without the /private prefix."""
    for path, name in ((root, "$PROOF"), (APPS, "$APPS"), (os.path.dirname(os.path.realpath(ergon)), "$ERGON_BIN")):
        for form in sorted({path, path.removeprefix("/private")}, key=len, reverse=True):
            text = text.replace(form, name)
    return text


transcript = open(os.path.join(evidence, "transcript.jsonl"), "w")
steps = []


def record(kind, **fields):
    entry = {"kind": kind, **fields}
    transcript.write(scrub(json.dumps(entry, ensure_ascii=False, sort_keys=True)) + "\n")
    transcript.flush()
    return entry


def cli(*args):
    done = subprocess.run([ergon, "catalog", *args], env=ENV, capture_output=True, text=True, timeout=60)
    out = "\n".join(line for line in done.stdout.splitlines() if " info org.p0deje" not in line)
    record("cli", command=["ergon", "catalog", *args], status=done.returncode, stdout=out)
    steps.append({"cli": " ".join(["ergon", "catalog", *args]), "status": done.returncode, "stdout": scrub(out)})
    if done.returncode != 0:
        sys.exit(f"ergon catalog {' '.join(args)} failed: {done.stderr}")
    return out


class AppServer:
    """codex app-server over stdio. Frames omit "jsonrpc", as the Codex protocol does."""

    def __init__(self, label):
        self.label = label
        self.proc = subprocess.Popen(["codex", "app-server", "--stdio"], cwd=root, env=ENV, text=True,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.lines = queue.Queue()
        self.stderr = []
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=lambda: self.stderr.extend(self.proc.stderr), daemon=True).start()
        self.next_id = 0
        self.request("initialize", {"clientInfo": {"name": "ergon_catalog_proof", "version": "1"},
                                    "capabilities": {"experimentalApi": True}})
        self.notify("initialized")
        started = self.request("thread/start", {"ephemeral": True, "cwd": root, "sandbox": "read-only",
                                                "baseInstructions": "Local catalog proof only."})
        self.thread = started["thread"]["id"]

    def _read(self):
        for line in self.proc.stdout:
            if line.strip():
                self.lines.put(json.loads(line))
        self.lines.put(None)

    def notify(self, method, params=None):
        frame = {"method": method, "params": params or {}}
        record("send", session=self.label, frame=frame)
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params, timeout=60):
        self.next_id += 1
        frame = {"id": self.next_id, "method": method, "params": params}
        record("send", session=self.label, frame=frame)
        self.proc.stdin.write(json.dumps(frame) + "\n")
        self.proc.stdin.flush()
        deadline = time.time() + timeout
        while True:
            message = self.lines.get(timeout=max(0.1, deadline - time.time()))
            if message is None:
                sys.exit(f"codex exited: {''.join(self.stderr[-10:])}")
            record("receive", session=self.label, frame=message)
            if message.get("id") == self.next_id and "method" not in message:
                if "error" in message:
                    return {"error": message["error"]}
                return message["result"]

    def status(self):
        result = self.request("mcpServerStatus/list", {"threadId": self.thread, "serverName": "ergon-catalog"})
        server = result["data"][0]
        return {"status": server.get("runtimeStatus"), "tools": sorted((server.get("tools") or {}).keys())}

    def call(self, tool, arguments):
        result = self.request("mcpServer/tool/call", {"threadId": self.thread, "server": "ergon-catalog",
                                                      "tool": tool, "arguments": arguments})
        return result

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()


def summary(result):
    if "error" in result:
        return {"error": result["error"]}
    return {"isError": bool(result.get("isError")), "structuredContent": result.get("structuredContent"),
            "text": [c.get("text") for c in result.get("content", []) if c.get("type") == "text"]}


run = {"codex": subprocess.run(["codex", "--version"], capture_output=True, text=True).stdout.strip(),
       "configSha256Before": digest(config_path)}

cli("register", timesheet)
cli("allow", "timesheet")

a = AppServer("A")
run["A1_status"] = a.status()
run["A1_timesheet"] = summary(a.call("timesheet__hoursLogged", {"project": "Acme"}))

cli("register", maccy, "enable-testing")
cli("list")
run["A2_maccy_before_allow"] = summary(a.call("maccy-testing__getClipboardItem", {"number": 1}))

cli("allow", "maccy-testing")
time.sleep(2.5)  # The aggregator polls the catalog every second and sends tools/list_changed.
run["A3_status_after_allow"] = a.status()
run["A3_maccy"] = summary(a.call("maccy-testing__getClipboardItem", {"number": 1}))
# The app's own policy still applies through the catalog: Maccy bounds number to 1...count.
run["A3_maccy_out_of_range"] = summary(a.call("maccy-testing__getClipboardItem", {"number": 4}))
a.close()

b = AppServer("B")
run["B_status"] = b.status()
run["B_timesheet"] = summary(b.call("timesheet__hoursLogged", {"project": "Acme"}))
run["B_maccy"] = summary(b.call("maccy-testing__getClipboardItem", {"number": 2}))
cli("deny", "maccy-testing")
time.sleep(2.5)
run["B_status_after_deny"] = b.status()
run["B_maccy_after_deny"] = summary(b.call("maccy-testing__getClipboardItem", {"number": 1}))
b.close()

c = AppServer("C")
run["C_status_after_deny"] = c.status()
run["C_maccy_after_deny"] = summary(c.call("maccy-testing__getClipboardItem", {"number": 1}))
c.close()

run["configSha256After"] = digest(config_path)
run["configUnchanged"] = run["configSha256Before"] == run["configSha256After"]
run["cli"] = steps
shutil.copy(config_path, os.path.join(evidence, "codex-config.toml"))
with open(os.path.join(evidence, "codex-config.toml")) as f:
    text = scrub(f.read())
with open(os.path.join(evidence, "codex-config.toml"), "w") as f:
    f.write(text)
with open(os.path.join(evidence, "run.json"), "w") as f:
    f.write(scrub(json.dumps(run, indent=2, ensure_ascii=False, sort_keys=True)) + "\n")
transcript.close()
shutil.rmtree(root)
print(json.dumps({k: v for k, v in run.items() if k != "cli"}, indent=2, ensure_ascii=False))
