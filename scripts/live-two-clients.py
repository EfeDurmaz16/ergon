"""Two MCP clients on one running Ergon app, with a person at the prompt.

Started by live-write-check.sh with the path of the built Timesheet copy. Each client is a real
`Timesheet mcp` process relaying to the open app. Prints one line per check and exits 1 on the
first one that fails.
"""
import tempfile
import os
import json
import subprocess
import sys
import threading

# The mcp process must not register in the real catalog. Receipts stay with the open app.
SCRATCH_ENV = dict(os.environ, ERGON_CATALOG_DIR=tempfile.mkdtemp(prefix="ergon-two-clients-"), ERGON_CATALOG_REGISTER="0")

app = sys.argv[1]


class Client:
    def __init__(self, name):
        self.name = name
        self.next_id = 0
        self.process = subprocess.Popen([app, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, env=SCRATCH_ENV)
        self.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                    "clientInfo": {"name": name, "version": "1"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def send(self, message):
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()

    def request(self, method, params):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params})
        while True:
            line = self.process.stdout.readline()
            if not line:
                fail("%s: the connection closed during %s" % (self.name, method))
            reply = json.loads(line)
            if reply.get("id") == self.next_id:
                if "error" in reply:
                    fail("%s: %s returned %s" % (self.name, method, reply["error"]))
                return reply["result"]

    def call(self, tool, arguments):
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        text = "".join(item.get("text", "") for item in result.get("content", []))
        code = result.get("_meta", {}).get("dev.ergon/error", {}).get("code")
        return {"error": result.get("isError", False), "code": code, "text": text}


def fail(message):
    print("FAILED  " + message)
    sys.exit(1)


def check(label, condition, got):
    if not condition:
        fail("%s (got %s)" % (label, got))
    print("ok      " + label)


codex = Client("Codex")
claude = Client("Claude Desktop")

first = codex.call("projects", {})
second = claude.call("projects", {})
check("both clients are served reads at the same time", not first["error"] and not second["error"], (first, second))

print('\nA sheet will say that an AI client that calls itself "Codex" wants to run logWork.')
print("Leave it open for a moment, then press Approve.\n")
held = {}
waiting = threading.Thread(target=lambda: held.update(codex.call("logWork", {"project": "Acme", "minutes": 45})))
waiting.start()
# Give the sheet time to appear, then try a second write and a read from the other client.
waiting.join(timeout=2.5)
blocked = claude.call("logWork", {"project": "Northwind", "minutes": 20})
check("a write from the other client while the sheet is open is write_pending", blocked["code"] == "write_pending", blocked)
read = claude.call("projects", {})
check("the other client's reads are still answered", not read["error"], read)
waiting.join()
check("the approved write ran once and returned the new total", not held["error"] and held["text"] == "350", held)

again = claude.call("logWork", {"project": "Acme", "minutes": 45})
check("the same call from the other client is a duplicate, with no new sheet", again["code"] == "duplicate", again)

print('\nNow "Claude Desktop" asks for clearLog, the strong write.')
print("Press Approve, then answer Touch ID or type your password.\n")
strong = claude.call("clearLog", {})
check("the strong write ran after Touch ID", not strong["error"] and strong["text"] == "cleared", strong)

for client in (codex, claude):
    client.process.stdin.close()
    client.process.wait(timeout=10)
