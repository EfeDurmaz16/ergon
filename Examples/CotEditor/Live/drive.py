"""Drive the Ergon CotEditor build unattended and record what a client sees.

    python3 drive.py <CotEditor.app> <receipts dir> <evidence dir>

Opens the app on a synthetic file, runs each scenario through `CotEditor mcp` over stdio, and
quits the app at the end, also when a step fails. Nothing is shown: the app starts in the background
with ERGON_DEMO_HIDDEN=1, which makes its windows transparent and keeps it out of the Dock.
Clicks and selections go through the DEBUG test hooks (DemoHooks.swift), never around the sheet.
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

app, receipts, evidence = (Path(p).resolve() for p in sys.argv[1:4])
binary = app / "Contents/MacOS/CotEditor"
container_tmp = Path.home() / "Library/Containers/dev.ergon.demo.CotEditor/Data/tmp"
evidence.mkdir(parents=True, exist_ok=True)

# Lines 1 to 6 are selected. "pear" and "apple" repeat inside the selection and again below it.
TEXT = "apple\npear\napple\nplum\npear\napple\n--- below the selection ---\npear\napple\n"
SELECTED = len("apple\npear\napple\nplum\npear\napple\n")


def hook(name, argument=""):
    """Post one distributed notification to the app's test hooks."""
    script = ("ObjC.import('Foundation'); $.NSDistributedNotificationCenter.defaultCenter."
              f"postNotificationNameObjectUserInfoDeliverImmediately('dev.ergon.demo.{name}', {json.dumps(argument)}, $(), true)")
    subprocess.run(["osascript", "-l", "JavaScript", "-e", script], check=True, capture_output=True, timeout=10)
    time.sleep(0.4)


def dump():
    target = container_tmp / "ergon-dump.txt"
    target.unlink(missing_ok=True)
    hook("dump")
    for _ in range(20):
        if target.exists():
            return target.read_text()
        time.sleep(0.1)
    return None


def session(log, calls, during=()):
    """One client: initialize, list, then each call. `during` hooks fire while the last call waits."""
    env = dict(os.environ, ERGON_RECEIPTS_DIR=str(receipts))
    proc = subprocess.Popen([str(binary), "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
    results = []

    def send(message, wait=True):
        log.write(">> " + json.dumps(message) + "\n")
        proc.stdin.write(json.dumps(message) + "\n")
        proc.stdin.flush()
        if not wait:
            return None
        line = proc.stdout.readline()
        log.write("<< " + line)
        return json.loads(line) if line.strip() else None

    try:
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "raw-driver", "version": "1"}}})
        send({"jsonrpc": "2.0", "method": "notifications/initialized"}, wait=False)
        for index, (tool, arguments) in enumerate(calls):
            timer = None
            if index == len(calls) - 1 and during:
                def act():
                    time.sleep(2.5)
                    for name, argument in during:
                        log.write(f"(while the request is shown: {name} {argument})\n")
                        hook(name, argument)
                        if name == "newdoc":  # the new window comes to the front a moment later
                            for _ in range(50):
                                if dump() == "":
                                    break
                                time.sleep(0.1)
                timer = threading.Thread(target=act)
                timer.start()
            started = time.time()
            results.append(send({"jsonrpc": "2.0", "id": index + 2, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}))
            log.write(f"(answered after {time.time() - started:.1f}s)\n")
            if timer:
                timer.join()
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
        log.write("stderr: " + proc.stderr.read().strip() + "\n")
    return results


def text_of(result):
    return result["result"]["content"][0]["text"]


def code_of(result):
    return result["result"].get("_meta", {}).get("dev.ergon/error", {}).get("code")


def scenario(name, check):
    with open(evidence / f"{name}.txt", "w") as log:
        try:
            check(log)
            log.write("PASS\n")
            print("PASS", name)
            return True
        except Exception as error:  # the run goes on, the summary says which failed
            log.write(f"FAIL {error!r}\n")
            print("FAIL", name, repr(error))
            return False


def expect(condition, message):
    if not condition:
        raise AssertionError(message)


def app_closed(log):
    results = session(log, [("selectionInfo", {}), ("deleteDuplicateLines", {})])
    expect(results[0]["result"].get("isError"), "a read with no app should fail")
    expect(results[1]["result"].get("isError"), "a write with no app should fail")


def approve_then_undo(log):
    hook("select", f"0,{SELECTED}")
    sheet = container_tmp / "ergon-sheet.txt"
    sheet.unlink(missing_ok=True)
    results = session(log, [("selectionInfo", {}), ("deleteDuplicateLines", {})], during=[("sheet", ""), ("dump", ""), ("press", "Approve")])
    shown = sheet.read_text() if sheet.exists() else ""
    log.write("the approval sheet showed:\n" + shown + "\n")
    expect(shown == "dupes.txt: 3 lines removed, from line 3.\n\n- apple\n  plum\n- pear\n- apple\n\nCan be undone: Edit > Undo Delete Duplicate Lines.", "the sheet shows the lines that go, and that Undo takes them back")
    while_shown = (container_tmp / "ergon-dump.txt").read_text()
    expect(while_shown == TEXT, "trying the action for the sheet changes nothing")
    info = json.loads(text_of(results[0]))
    expect(info == {"document": "dupes.txt", "selectedLines": 6, "duplicateLines": 3}, f"unexpected selectionInfo {info}")
    expect(not results[1]["result"].get("isError"), "the approved write should succeed")
    after = dump()
    log.write("document after approve:\n" + after)
    expect(after == "apple\npear\nplum\n--- below the selection ---\npear\napple\n", "only duplicates inside the selection go")
    title = container_tmp / "ergon-undo.txt"
    title.unlink(missing_ok=True)
    hook("undo")
    restored = dump()
    log.write("document after Edit > Undo:\n" + restored)
    expect(restored == TEXT, "Undo restores the text")
    menu = title.read_text() if title.exists() else ""
    log.write("\nthe Edit menu item was: " + menu + "\n")
    expect(menu.startswith("Undo ") and len(menu) > len("Undo "), f"the undo step has a name, got {menu!r}")


def deny(log):
    hook("select", f"0,{SELECTED}")
    results = session(log, [("deleteDuplicateLines", {})], during=[("press", "Deny")])
    expect(results[0]["result"].get("isError"), "a denied write is an error")
    expect(dump() == TEXT, "nothing changed")


def empty_selection(log):
    hook("select", "0,0")
    results = session(log, [("deleteDuplicateLines", {})])
    expect(results[0]["result"].get("isError") and "Select the lines" in text_of(results[0]), "refused without asking")
    expect(dump() == TEXT, "nothing changed")


def selection_changed(log):
    hook("select", f"0,{SELECTED}")
    results = session(log, [("deleteDuplicateLines", {})], during=[("select", "0,11"), ("press", "Approve")])
    expect(code_of(results[0]) == "context_changed", f"expected context_changed, got {results[0]}")
    expect("selection" in text_of(results[0]), "the reason names the selection")
    expect(dump() == TEXT, "nothing was written")


def document_changed(log):
    hook("select", f"0,{SELECTED}")
    results = session(log, [("deleteDuplicateLines", {})], during=[("newdoc", ""), ("press", "Approve")])
    expect(code_of(results[0]) == "context_changed", f"expected context_changed, got {results[0]}")
    expect("document" in text_of(results[0]).lower(), "the reason names the document")
    expect(dump() == "", "the new document is in front and still empty")


def menu_command(log):
    # Lines 1 to 6 without the last line break, so the sorted lines end where the selection did.
    hook("select", f"0,{SELECTED - 1}")
    results = session(log, [("sortLines", {})], during=[("press", "Approve")])
    expect(not results[0]["result"].get("isError"), f"the approved command should run, got {results[0]}")
    after = dump()
    log.write("document after Sort Lines:\n" + after)
    expect(after == "apple\napple\napple\npear\npear\nplum\n--- below the selection ---\npear\napple\n", "only the selected lines are sorted")
    title = container_tmp / "ergon-undo.txt"
    title.unlink(missing_ok=True)
    hook("undo")
    expect(dump() == TEXT, "Undo restores the text")
    menu = title.read_text() if title.exists() else ""
    log.write("\nthe Edit menu item was: " + menu + "\n")
    expect(menu == "Undo Sort Lines", f"the undo step keeps CotEditor's own name, got {menu!r}")


def menu_disabled(log):
    hook("select", f"0,{SELECTED}")
    hook("editable", "0")
    try:
        started = time.time()
        results = session(log, [("sortLines", {}), ("deleteDuplicateLines", {})])
        # Nobody presses anything here: both are refused before a sheet is shown.
        expect(time.time() - started < 10, "refused without waiting for an answer")
        for result in results:
            expect(code_of(result) == "command_unavailable", f"expected command_unavailable, got {result}")
            expect("disabled in the menu" in text_of(result), "the reason says the menu item is disabled")
        expect(dump() == TEXT, "nothing was written")
    finally:
        hook("editable", "1")


def main():
    ok = [scenario("01-app-closed", app_closed)]
    folder = Path(tempfile.mkdtemp(prefix="ergon-cot-"))
    document = folder / "dupes.txt"
    document.write_text(TEXT)
    subprocess.run(["open", "-g", "-n", "--env", "ERGON_DEMO_HIDDEN=1", "--env", "ERGON_DEMO_HOOKS=1", "--env", f"ERGON_RECEIPTS_DIR={receipts}", "-a", str(app), str(document),
                    "--args", "-ApplePersistenceIgnoreState", "YES"], check=True)  # no windows restored from an earlier run
    try:
        for _ in range(60):
            if dump() == TEXT:
                break
            time.sleep(0.5)
        else:
            raise SystemExit("CotEditor did not open the document in 30 s")
        ok += [
            scenario("02-approve-then-undo", approve_then_undo),
            scenario("03-deny", deny),
            scenario("04-empty-selection", empty_selection),
            scenario("05-selection-changed", selection_changed),
            # The menu scenarios run first: the next one leaves an empty document in front.
            scenario("07-menu-command", menu_command),
            scenario("08-menu-command-disabled", menu_disabled),
            scenario("06-document-changed", document_changed),
        ]
    finally:
        # Only the demo build, by its executable path. The user's own CotEditor is left alone.
        subprocess.run(["pkill", "-f", str(binary)], check=False)
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    main()
