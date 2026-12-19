#!/usr/bin/env python3
"""Writes the pages that are made from other sources, so they cannot drift from them.

    python3 Site/guides.py record [--check]   run `ergon connect <client> --dry-run` for each
                                              client and keep the entry it would write
    python3 Site/guides.py write [--check]    write docs/setup/<client>.md and docs/troubleshooting.md

`record` needs a built `ergon` (ERGON_BIN, or `ergon` on PATH). It works in a scratch folder with
its own HOME, so no client config of yours is read or changed. `write` is plain Python.

Where each fact comes from:
- the config file of a client: the table under "ergon connect" in docs/connect.md
- the name a client sends: the table under "Per-client grants" in docs/local-catalog.md
- what to do after connecting: `reloadHint` in Tools/Sources/ErgonConnect/Client.swift
- the entry itself: the recorded dry run in docs/setup/entries/
- every doctor state: the tables in docs/connect.md, which a Swift test ties to `Doctor.knownIDs`

With --check nothing is written: the step fails if what it would write differs from the file.
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SETUP = REPO_ROOT / "docs" / "setup"
ENTRIES = SETUP / "entries"
TROUBLE = REPO_ROOT / "docs" / "troubleshooting.md"
CONNECT = REPO_ROOT / "docs" / "connect.md"
CATALOG = REPO_ROOT / "docs" / "local-catalog.md"
CLIENT_SWIFT = REPO_ROOT / "Tools" / "Sources" / "ErgonConnect" / "Client.swift"
DOCTOR_SOURCES = REPO_ROOT / "Tools" / "Sources" / "ErgonConnect"

# The id `ergon connect` takes, the name in the docs tables, and the Swift case.
CLIENTS = [
    ("codex", "Codex", "codex"),
    ("claude-code", "Claude Code", "claudeCode"),
    ("cursor", "Cursor", "cursor"),
    ("claude-desktop", "Claude Desktop", "claudeDesktop"),
    ("gemini", "Gemini CLI", "gemini"),
]


def table_rows(text: str, first_header: str) -> list[list[str]]:
    """The body rows of the Markdown table whose first header cell is `first_header`."""
    lines = text.splitlines()
    for index, line in enumerate(lines):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.startswith("|") and cells and cells[0] == first_header:
            rows = []
            for row in lines[index + 2:]:
                if not row.startswith("|"):
                    break
                # A pipe inside a code span is part of the cell.
                rows.append([c.strip() for c in re.split(r"(?<!\\)\|(?=(?:[^`]*`[^`]*`)*[^`]*$)", row.strip().strip("|"))])
            return rows
    raise SystemExit(f"guides.py: no table starting with '{first_header}'")


def relink(text: str, source: str) -> str:
    """Markdown copied from docs/<source> with its links made right for a page in docs/setup."""
    def fix(match: re.Match) -> str:
        target = match.group(1)
        if re.match(r"[a-z]+://", target):
            return match.group(0)
        return f"](../{source}{target})" if target.startswith("#") else f"](../{target})"
    return re.sub(r"\]\(([^)]+)\)", fix, text)


def reload_hints() -> dict[str, str]:
    source = CLIENT_SWIFT.read_text(encoding="utf-8")
    body = source[source.index("var reloadHint"):]
    body = body[: body.index("\n    }\n")]
    return dict(re.findall(r'case \.(\w+): "([^"]+)"', body))


# ---------------------------------------------------------------------------
# The recorded entries
# ---------------------------------------------------------------------------


def record_entry(ergon: str, client: str) -> str:
    with tempfile.TemporaryDirectory(prefix="ergon-setup.") as scratch:
        home = Path(scratch).resolve() / "home"
        home.mkdir()
        env = {
            k: v for k, v in os.environ.items() if k not in ("CODEX_HOME", "CLAUDE_CONFIG_DIR")
        } | {
            "HOME": str(home), "ERGON_CATALOG_DIR": str(home / "catalog"),
            "ERGON_RECEIPTS_DIR": str(home / "receipts"), "ERGON_CATALOG_REGISTER": "0",
        }
        run = subprocess.run([ergon, "connect", client, "--dry-run"], cwd=home, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if run.returncode != 0:
            raise SystemExit(f"guides.py: ergon connect {client} --dry-run exited with {run.returncode}:\n{run.stdout}{run.stderr}")
        added = [line[1:] for line in run.stdout.splitlines() if line.startswith("+") and not line.startswith("+++")]
        if not added:
            raise SystemExit(f"guides.py: ergon connect {client} --dry-run printed no entry:\n{run.stdout}")
        text = "\n".join(added) + "\n"
        # The path of the ergon that ran is this machine's. The page says what stands there.
        for spelling in {ergon, str(Path(ergon).resolve())}:
            text = text.replace(spelling, "/path/to/ergon")
        return text


# ---------------------------------------------------------------------------
# The pages
# ---------------------------------------------------------------------------


def setup_page(client: str, name: str, case: str) -> str:
    files = {row[0]: row[1] for row in table_rows(CONNECT.read_text(encoding="utf-8"), "Client")}
    sent = {row[0].strip("`"): row for row in table_rows(CATALOG.read_text(encoding="utf-8"), "`--client` and `ergon connect`")}
    entry = (ENTRIES / f"{client}.txt").read_text(encoding="utf-8").rstrip("\n")
    language = "toml" if client == "codex" else "json"
    out = [
        f"# Set up {name}",
        "",
        "This page is written by `scripts/render-guides.sh` from [connect.md](../connect.md), [local-catalog.md](../local-catalog.md) and a recorded run of `ergon connect`. Edit those, not this file.",
        "",
        "## Connect",
        "",
        "In the project folder of an app that `ergon init` has set up:",
        "",
        "```sh",
        f"ergon connect {client}",
        "```",
        "",
        f"It shows the change to {files[name]} as a diff, asks, keeps a backup beside the file, and writes. `--dry-run` only shows the diff.",
        "",
        f"Then: {reload_hints()[case]}",
        "",
        "## What it writes",
        "",
        f"One entry named `ergon`. It reaches every app you allowed with `ergon catalog allow`. This is what a run on an empty config adds, with the path of your `ergon` in place of `/path/to/ergon`:",
        "",
        f"```{language}",
        entry,
        "```",
        "",
        "To add it by hand, put those lines in the file. To connect one app on its own instead of the catalog, run `ergon connect " + client + " --per-app`.",
        "",
        "## Allow this client only",
        "",
        "```sh",
        f"ergon catalog allow <app> --client {client}",
        "```",
        "",
        f"`--client {client}` matches the name {name} sends when it connects: {sent[client][1]}. How that name is known: {relink(sent[client][2].rstrip('.'), 'local-catalog.md')}."
        + " A client names itself, so this is a way to choose what each client sees, not a security boundary.",
        "",
    ]
    if client == "codex":
        out += [
            "## See new apps without a new session",
            "",
            "`ergon connect codex --live-list` also sets `features.mcp_tool_list_changed = true`. Without it an open Codex session keeps the tool list it started with. Codex marks that feature as under development, so it may change. See [Codex and `tools/list_changed`](../local-catalog.md#codex-and-toolslist_changed).",
            "",
        ]
    out += [
        "## How far this was tested",
        "",
        "`ergon connect` was run against Codex in a real session. For Claude Desktop, Claude Code, Cursor and Gemini CLI the file is written in the documented shape and covered by tests, and those clients were not started to confirm it. The exact statement is in [connect.md](../connect.md#ergon-connect).",
        "",
        "## When it does not work",
        "",
        f"Run `ergon doctor` in the project folder. Each line it prints for {name} has a name in brackets; look it up in [troubleshooting](../troubleshooting.md).",
        "",
    ]
    return "\n".join(out)


STATUS_ORDER = ["FAIL", "warn", "skip", "ok"]
STATUS_TITLE = {
    "FAIL": "A tool call would fail",
    "warn": "It works, but something you probably want is not set up",
    "skip": "Not checked",
    "ok": "Hints",
}


def doctor_states() -> list[tuple[str, str, str, str]]:
    """(id, status, meaning, fix) for every state in the two tables of docs/connect.md."""
    text = CONNECT.read_text(encoding="utf-8")
    states = []
    for name, status, meaning in (row[:3] for row in table_rows(text, "Name")):
        fix = ""
        match = re.search(r"\s*Fix: (.+)$", meaning)
        if match:
            fix, meaning = match.group(1).strip(), meaning[: match.start()].rstrip(". ")
        states.append((name.strip("`"), status, meaning, fix))
    for name, meaning, fix in (row[:3] for row in table_rows(text, "State")):
        states.append((name.strip("`"), "warn", meaning, fix))
    return states


def known_ids() -> set[str]:
    """Every state id in the `...IDs = [...]` lists of the doctor sources."""
    ids: set[str] = set()
    for file in sorted(DOCTOR_SOURCES.glob("Doctor*.swift")):
        for block in re.findall(r"static let \w*IDs(?:: \[String\])? = \[(.*?)\]", file.read_text(encoding="utf-8"), re.S):
            ids.update(re.findall(r'"([a-z][a-z0-9_]+)"', block))
    return ids


def troubleshooting_page() -> str:
    states = doctor_states()
    out = [
        "# Troubleshooting",
        "",
        "This page is written by `scripts/render-guides.sh` from the tables in [connect.md](connect.md), which a test ties to the states `ergon doctor` can name. Edit those, not this file.",
        "",
        "Run `ergon doctor` in the app's project folder. It changes nothing. Each line that is not `ok` ends with a name in brackets, such as `[app_not_built]`, and usually a `Fix:` line with the command to run. Find the name below. `ergon doctor --fix` applies the fixes that are safe to apply.",
        "",
        "An error a client gets during a call is a different list: see [what a client can rely on](mcp.md#what-a-client-can-rely-on).",
        "",
    ]

    def group(status: str) -> str:
        for known in STATUS_ORDER:
            if status.startswith(known):
                return known
        return "warn"

    for status in STATUS_ORDER:
        chosen = [s for s in states if group(s[1]) == status]
        if not chosen:
            continue
        out += [f"## {STATUS_TITLE[status]}", ""]
        for name, shown, meaning, fix in chosen:
            out += [f"### {name}", ""]
            sentence = meaning[0].upper() + meaning[1:]
            out += [sentence if sentence.endswith(".") else sentence + ".", ""]
            if shown not in STATUS_ORDER:
                out += [f"Shown as: {shown}.", ""]
            if fix:
                out += [f"Fix: {fix if fix.endswith('.') or fix.endswith('`') else fix + '.'}", ""]
    return "\n".join(out).rstrip() + "\n"


def write_or_check(path: Path, content: str, check: bool) -> int:
    name = path.relative_to(REPO_ROOT)
    if check:
        if not path.is_file() or path.read_text(encoding="utf-8") != content:
            print(f"guides: {name} is not what its sources give now. Run scripts/render-guides.sh.", file=sys.stderr)
            return 1
        return 0
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    print(name)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Write or check the generated guides.")
    parser.add_argument("step", choices=["record", "write"])
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    failed = 0
    if args.step == "record":
        ergon = os.environ.get("ERGON_BIN") or shutil.which("ergon")
        if not ergon:
            raise SystemExit("guides.py: set ERGON_BIN to a built ergon, or put ergon on PATH")
        for client, _, _ in CLIENTS:
            failed += write_or_check(ENTRIES / f"{client}.txt", record_entry(ergon, client), args.check)
        return 1 if failed else 0
    missing = sorted(known_ids() - {state[0] for state in doctor_states()})
    if missing:
        print(f"guides: docs/connect.md has no row for: {', '.join(missing)}", file=sys.stderr)
        failed += 1
    for client, name, case in CLIENTS:
        failed += write_or_check(SETUP / f"{client}.md", setup_page(client, name, case), args.check)
    failed += write_or_check(TROUBLE, troubleshooting_page(), args.check)
    if args.check and not failed:
        print("guides: the setup pages and the troubleshooting page are current.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
