#!/usr/bin/env python3
"""Records the terminal demo and draws it, so the picture is always a real run.

    python3 Site/demo.py record [--check]   run the commands, write docs/demo/init.txt
    python3 Site/demo.py draw [--check]     draw docs/images/init-demo.svg from that text

`record` needs a built `ergon` (ERGON_BIN, or `ergon` on PATH) and Swift. It works in a scratch
folder with its own HOME, catalog and receipts, and opens no window. `draw` is plain Python, so
the site check can prove the picture matches the text without Swift.

With --check nothing is written: the step fails if what it would write differs from the file.
"""
from __future__ import annotations

import argparse
import html
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TRANSCRIPT = REPO_ROOT / "docs" / "demo" / "init.txt"
PICTURE = REPO_ROOT / "docs" / "images" / "init-demo.svg"

# What the reader sees typed, and what is run for it. {home} and {repo} are filled in.
STEPS = [
    ("mkdir ~/try && cd ~/try", None),
    (
        "ergon init --example --yes --direct --no-catalog --ergon-path ~/src/ergon",
        ["init", "--example", "--yes", "--direct", "--no-catalog", "--ergon-path", "{repo}"],
    ),
]
WIDTH = 100  # columns; a longer line is cut and marked


def normalize(text: str, home: Path, repo: Path) -> list[str]:
    """Output with everything that differs between two runs or two machines taken out."""
    for path, shown in ((home, "~"), (repo, "~/src/ergon")):
        resolved = str(path.resolve())
        # macOS reports the temp folder as /var/... or /private/var/...; take out both.
        spellings = {str(path), resolved, "/private" + str(path), resolved.removeprefix("/private")}
        for spelling in sorted(spellings, key=len, reverse=True):
            text = text.replace(spelling, shown)
    lines = []
    for line in text.replace("\t", "  ").splitlines():
        line = line.rstrip()
        line = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", line)
        # Build progress: "[19 / 67] ErgonMCP", "[Planning deferred tasks]". It differs on every run.
        # Build progress. The newer build system prints "[Compiling 3/9] X"; the older one prints
        # "[8/31] Compiling ErgonCore X.swift". A result such as ["Acme","Northwind"] is neither.
        if re.match(r"^\[\d+\s*/\s*\d+\]( |$)", line) or re.match(r"^\[[A-Z][A-Za-z-]*( [a-z]+)*( \d+\s*/\s*\d+)?\]( \S+)?$", line) or line.startswith(("Building for", "warning: ")):
            continue
        # Compiler warnings from the build, with their source excerpt and footnote. They belong to
        # the toolchain in use, not to what ergon prints.
        if re.match(r"^\S+:\d+:\d+: (warning|note): ", line) or re.match(r"^\s*\d*\s*\|", line) or re.match(r"^\[#\w+\]: <", line):
            continue
        line = re.sub(r"Build complete! \(.*\)", "Build complete!", line)
        # How long the app build took differs on every run.
        # Warning counts belong to the toolchain, like the warnings themselves.
        line = re.sub(r"^Built in \d+ s(, \d+ warning line\(s\) in the log)?\.$", "Built.", line)
        # Timings of the direct check differ on every run too.
        line = re.sub(r"^Startup: [\d.]+ s, tool list \d+ ms$", "Startup: 0.0 s, tool list 0 ms", line)
        # SwiftPM's two build systems put the binary in different folders.
        line = re.sub(r"\.build/\S*?/?(\w+) mcp$", r".build/debug/\1 mcp", line)
        if len(line) > WIDTH:
            line = line[: WIDTH - 1] + "…"
        lines.append(line)
    # Taking lines out can leave two blank lines in a row.
    lines = [line for index, line in enumerate(lines) if line or (index > 0 and lines[index - 1])]
    while lines and not lines[-1]:
        lines.pop()
    return lines


def record() -> str:
    ergon = os.environ.get("ERGON_BIN") or shutil.which("ergon")
    if not ergon:
        raise SystemExit("demo.py: set ERGON_BIN to a built ergon, or put ergon on PATH")
    with tempfile.TemporaryDirectory(prefix="ergon-demo.") as scratch:
        scratch_path = Path(scratch).resolve()
        home = scratch_path / "home"
        app = home / "try"  # empty: --example writes the app it then works on
        app.mkdir(parents=True)
        # The app this builds registers itself and writes receipts when it runs. Keep both, and
        # everything else it could write under HOME, inside the scratch folder.
        env = dict(
            os.environ, HOME=str(home), ERGON_CATALOG_DIR=str(scratch_path / "catalog"),
            ERGON_RECEIPTS_DIR=str(scratch_path / "receipts"), ERGON_CATALOG_REGISTER="0",
        )
        out: list[str] = []
        for shown, arguments in STEPS:
            out.append(f"$ {shown}")
            if arguments is None:
                continue
            argv = [ergon] + [a.format(repo=REPO_ROOT, home=home) for a in arguments]
            run = subprocess.run(argv, cwd=app, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
            lines = normalize(run.stdout + run.stderr, home, REPO_ROOT)
            if run.returncode != 0:
                raise SystemExit(f"demo.py: `{shown}` exited with {run.returncode}:\n" + "\n".join(lines[-30:]))
            out += lines + [""]
        while out and not out[-1]:
            out.pop()
        return "\n".join(out) + "\n"


# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------

LINE, CHAR, PAD, BAR = 19, 7.85, 20, 34


def draw(transcript: str) -> str:
    """An SVG of a terminal. Each command and its output appear in turn, then stay.

    With reduced motion, or where the animation does not run, everything is shown at once.
    """
    lines = transcript.rstrip("\n").split("\n")
    width = round(PAD * 2 + CHAR * WIDTH)
    height = BAR + PAD * 2 + LINE * len(lines)
    text = []
    step, delay = -1, 0.0
    for index, line in enumerate(lines):
        if line.startswith("$ "):
            step += 1
            delay = 0.4 + step * 1.6
        kind = "cmd" if line.startswith("$ ") else "head" if line.startswith("== ") else "ok" if line.startswith(("verified", "1/1 verified", "Verified")) else "out"
        y = BAR + PAD + LINE * index + 14
        when = delay if kind == "cmd" else delay + 0.5
        body = html.escape(line[2:] if kind == "cmd" else line)
        prompt = '<tspan class="p">$ </tspan>' if kind == "cmd" else ""
        text.append(f'<text class="{kind}" x="{PAD}" y="{y}" style="animation-delay:{when:.1f}s" xml:space="preserve">{prompt}{body}</text>')
    title = "A terminal: in an empty folder, ergon init --example writes a small app named Pantry, scans it, adds one read, builds, calls it and ends with 1/1 verified."
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}" role="img" aria-label="{html.escape(title)}">
<title>{html.escape(title)}</title>
<style>
text {{ font: 13px ui-monospace, "SF Mono", Menlo, Consolas, monospace; fill: #C9CCD1; opacity: 0; animation: show 0.01s linear forwards; }}
.cmd {{ fill: #FFFFFF; }}
.p {{ fill: #7C828C; }}
.head {{ fill: #FFFFFF; font-weight: 600; }}
.ok {{ fill: #8FB4F0; }}
@keyframes show {{ to {{ opacity: 1; }} }}
@media (prefers-reduced-motion: reduce) {{ text {{ animation: none; opacity: 1; }} }}
</style>
<rect width="{width}" height="{height}" rx="12" fill="#17181C"/>
<circle cx="22" cy="17" r="5" fill="#3A3D44"/><circle cx="40" cy="17" r="5" fill="#3A3D44"/><circle cx="58" cy="17" r="5" fill="#3A3D44"/>
{chr(10).join(text)}
</svg>
"""


def write_or_check(path: Path, content: str, check: bool, hint: str) -> int:
    name = path.relative_to(REPO_ROOT)
    if check:
        if not path.is_file() or path.read_text(encoding="utf-8") != content:
            if path.is_file():
                import difflib
                sys.stderr.writelines(list(difflib.unified_diff(
                    path.read_text(encoding="utf-8").splitlines(True), content.splitlines(True), str(name), "now"))[:40])
            print(f"demo: {name} is not what {hint} gives now.", file=sys.stderr)
            return 1
        print(f"demo: {name} is current.")
        return 0
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    print(name)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Record or draw the Ergon terminal demo.")
    parser.add_argument("step", choices=["record", "draw"])
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    if args.step == "record":
        return write_or_check(TRANSCRIPT, record(), args.check, "a run of scripts/render-terminal-demo.sh")
    if not TRANSCRIPT.is_file():
        raise SystemExit("demo.py: docs/demo/init.txt does not exist. Run scripts/render-terminal-demo.sh.")
    return write_or_check(PICTURE, draw(TRANSCRIPT.read_text(encoding="utf-8")), args.check, "docs/demo/init.txt")


if __name__ == "__main__":
    sys.exit(main())
