#!/usr/bin/env python3
"""Writes the API reference from the compiler's own symbol graph, and checks doc comments.

    python3 Site/api.py --symbols <folder>            write docs/api/<Module>.md
    python3 Site/api.py --symbols <folder> --check    fail if a page is stale, or if a public
                                                      symbol has no doc comment

The folder is what `swift package dump-symbol-graph` writes. scripts/render-api-docs.sh runs
both steps. Only the standard library is used.

A public symbol needs a doc comment unless it is in docs/api/undocumented.txt. That file is the
list of symbols that had none when the check was added. It may only get shorter: a symbol that
is new must be documented, and a line whose symbol is now documented or gone must be deleted.
"""
from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = REPO_ROOT / "docs" / "api"
BASELINE = OUT_DIR / "undocumented.txt"

# The libraries an app or a client links. Each gets one page.
MODULES = {
    "ErgonCore": "Actions, approvals, receipts and the settings every Ergon server reads.",
    "ErgonMCP": "The MCP server an app runs, the approval prompt, and the local catalog.",
    "ErgonAccess": "The AI access pane and the first-run explainer, for the person using the app.",
    "ErgonClient": "A Swift client for AI apps and agents that call Mac apps through the catalog.",
}

# Members a protocol asks for. The protocol documents them, so a comment here would only repeat it.
WITNESSES = {
    "init(from:)", "encode(to:)", "body", "description", "debugDescription", "errorDescription",
    "==(_:_:)", "!=(_:_:)", "<(_:_:)", "hash(into:)", "hashValue", "id", "rawValue", "init(rawValue:)", "allCases",
    # ExpressibleBy...Literal: what lets a value be written as a literal.
    "init(stringLiteral:)", "init(integerLiteral:)", "init(floatLiteral:)", "init(booleanLiteral:)",
    "init(arrayLiteral:)", "init(dictionaryLiteral:)", "init(nilLiteral:)",
}
# What ActionInput and ActionOutput ask for. The requirement is documented on the protocol; a type
# that conforms, such as String or Date, repeats it without saying anything new.
CONFORMANCES = {"actionInputSchema", "actionOutputSchema", "actionOutputFields", "decodeActionInput(_:)"}
PROTOCOLS = {"ActionInput", "ActionOutput", "ActionOutputObject"}

TYPE_KINDS = {"swift.struct", "swift.class", "swift.enum", "swift.protocol", "swift.typealias", "swift.actor"}
KIND_NAMES = {
    "swift.struct": "struct", "swift.class": "class", "swift.enum": "enum", "swift.protocol": "protocol",
    "swift.typealias": "typealias", "swift.actor": "actor", "swift.func": "func", "swift.var": "var",
    "swift.enum.case": "case", "swift.init": "init", "swift.method": "func", "swift.type.method": "static func",
    "swift.property": "var", "swift.type.property": "static var", "swift.subscript": "subscript",
    "swift.type.subscript": "static subscript", "swift.func.op": "operator", "swift.associatedtype": "associatedtype",
    "swift.macro": "macro",
}


class Symbol:
    def __init__(self, raw: dict, extends: str | None) -> None:
        self.kind = raw["kind"]["identifier"]
        self.path = raw["pathComponents"]
        self.name = ".".join(self.path)
        declaration = " ".join("".join(f["spelling"] for f in raw.get("declarationFragments", [])).split())
        # Swift 6.3 spells a type nested in the enclosing one in full (`CallLimits.Rate`), 6.4 by
        # its own name (`Rate`). The page uses the short name, whichever toolchain made the graph.
        for outer in self.path[:-1]:
            declaration = re.sub(rf"(?<![\w.]){re.escape(outer)}\.(?=[A-Z])", "", declaration)
        self.declaration = declaration
        self.doc = "\n".join(line["text"] for line in raw.get("docComment", {}).get("lines", [])).strip()
        # A conformance's member is documented on its protocol. Swift 6.3 copies that comment onto
        # every conforming type, 6.4 does not; the page shows it once, on the protocol.
        if self.path[-1] in CONFORMANCES and self.path[0] not in PROTOCOLS:
            self.doc = ""
        self.extends = extends  # the module of the type this extends, when it is not ours

    @property
    def needs_doc(self) -> bool:
        if self.path[-1] in CONFORMANCES and self.path[0] not in PROTOCOLS:
            return False
        return self.kind != "swift.extension" and self.path[-1] not in WITNESSES

    @property
    def label(self) -> str:
        return f"{KIND_NAMES.get(self.kind, self.kind)} {self.name}"

    @property
    def summary(self) -> str:
        """The first paragraph of the doc comment, on one line."""
        first = self.doc.split("\n\n")[0]
        # A comment that is only a parameter list has no sentence to show.
        return "" if first.lstrip().startswith("- ") else " ".join(first.split())


def reexported(raw: dict, module: str) -> bool:
    """A symbol another module declares, listed here because this module exports that import.

    ErgonMCP has `@_exported import ErgonCore`, so its symbol graph repeats ErgonCore's symbols,
    without their doc comments and without a source location. They are documented once, on
    their own module's page.
    """
    precise = raw.get("identifier", {}).get("precise", "")
    return "location" not in raw and precise.startswith("s:") and not precise.startswith(f"s:{len(module)}{module}")


def projected(raw: dict) -> bool:
    """The `$name` a property wrapper such as `@TaskLocal` adds next to `name`.

    Some toolchains list it as a public symbol and some do not, so the reference leaves it out.
    It is the wrapper itself, documented where the property is.
    """
    return raw["pathComponents"][-1].startswith("$")


def load(folder: Path, module: str) -> list[Symbol]:
    """Every public symbol of a module, extensions to other modules' types included."""
    symbols: dict[tuple, Symbol] = {}
    files = [folder / f"{module}.symbols.json"] + sorted(folder.glob(f"{module}@*.symbols.json"))
    if not files[0].is_file():
        raise SystemExit(f"api.py: {files[0]} does not exist. Run scripts/render-api-docs.sh.")
    for file in files:
        extends = file.name.split("@")[1].split(".")[0] if "@" in file.name else None
        for raw in json.loads(file.read_text(encoding="utf-8"))["symbols"]:
            if reexported(raw, module) or projected(raw):
                continue
            symbol = Symbol(raw, extends)
            # Overloads share a path. The declaration tells them apart.
            symbols[(symbol.name, symbol.kind, symbol.declaration)] = symbol
    return sorted(symbols.values(), key=lambda s: (s.name.lower(), s.kind, s.declaration))


def render(module: str, about: str, symbols: list[Symbol]) -> str:
    out = [f"# {module} API", "", about, ""]
    out += [f"This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/{module}`. Edit those, not this file.", ""]
    own = [s for s in symbols if not s.extends and s.kind != "swift.extension"]
    types = [s for s in own if len(s.path) == 1 and s.kind in TYPE_KINDS]
    free = [s for s in own if len(s.path) == 1 and s.kind not in TYPE_KINDS]
    nested = [s for s in own if len(s.path) > 1 and s.kind in TYPE_KINDS]

    def section(symbol: Symbol) -> None:
        out.extend([f"## {symbol.name}", "", "```swift", symbol.declaration, "```", ""])
        if symbol.doc:
            out.extend([symbol.doc, ""])
        prefix = symbol.path
        members = [
            s for s in own
            if s.path[:-1] == prefix and s.kind not in TYPE_KINDS and s.path[-1] not in WITNESSES
        ]
        for member in members:
            out.append(f"- `{member.declaration}`" + (f"  \n  {member.summary}" if member.summary else ""))
        if members:
            out.append("")

    for symbol in sorted(types + nested, key=lambda s: s.name.lower()):
        section(symbol)
    if free:
        out.extend(["## Functions and values", ""])
        for symbol in free:
            out.append(f"- `{symbol.declaration}`" + (f"  \n  {symbol.summary}" if symbol.summary else ""))
        out.append("")
    extensions = [s for s in symbols if s.extends and s.kind != "swift.extension"]
    if extensions:
        out.extend(["## Added to other types", ""])
        for symbol in extensions:
            where = f"`{symbol.path[0]}` ({symbol.extends})"
            out.append(f"- On {where}: `{symbol.declaration}`" + (f"  \n  {symbol.summary}" if symbol.summary else ""))
        out.append("")
    return "\n".join(out).rstrip() + "\n"


def undocumented(folder: Path) -> list[str]:
    lines = set()
    for module in MODULES:
        for symbol in load(folder, module):
            if symbol.needs_doc and not symbol.doc:
                lines.add(f"{module}\t{symbol.label}")
    return sorted(lines)


def read_baseline(path: Path = BASELINE) -> list[str]:
    if not path.is_file():
        return []
    return [line for line in path.read_text(encoding="utf-8").splitlines() if line and not line.startswith("#")]


BASELINE_HEADER = (
    "# Public symbols that had no doc comment when the check was added. One per line: module, tab, symbol.\n"
    "# This list may only get shorter. Document a symbol, then delete its line.\n"
)


def check_docs(missing: list[str], baseline: list[str]) -> list[str]:
    """What is wrong, one line each. Empty means the check passes."""
    problems = [f"no doc comment: {line.replace(chr(9), ' ')}" for line in missing if line not in set(baseline)]
    problems += [
        f"documented or gone, so delete its line from docs/api/undocumented.txt: {line.replace(chr(9), ' ')}"
        for line in baseline if line not in set(missing)
    ]
    return problems


def skeleton(page: str) -> list[str]:
    """A page without its declarations: the symbols, their order, and their comments.

    Swift toolchains spell one declaration differently (`Self` or the type, closure parameter
    labels, `@Sendable` on a closure type, a nested type with or without its parent), and CI's
    toolchain is not always the one that rendered the committed page. The check compares what
    the sources say, not how a toolchain spells it.
    """
    lines, code = [], False
    for line in page.splitlines():
        if line.startswith("```"):
            code = not code
            lines.append(line)
        elif code:
            lines.append("<declaration>")
        elif line.startswith("- "):
            # `- On `Array` (Swift): `decl`  ` keeps "On `Array` (Swift):"; `- `decl`  ` keeps nothing.
            head = re.match(r"- (On `[^`]+` \([^)]*\): )?", line)
            lines.append("- " + (head.group(1) or "") + "<declaration>" + ("  " if line.endswith("  ") else ""))
        else:
            lines.append(line)
    return lines


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Write or check the Ergon API reference.")
    parser.add_argument("--symbols", type=Path, required=True, help="folder of *.symbols.json files")
    parser.add_argument("--check", action="store_true", help="write nothing; fail if a page is stale or a doc comment is missing")
    parser.add_argument("--write-baseline", action="store_true", help="rewrite docs/api/undocumented.txt from what is missing now")
    args = parser.parse_args(argv)

    pages = {module: render(module, about, load(args.symbols, module)) for module, about in MODULES.items()}
    missing = undocumented(args.symbols)
    if args.write_baseline:
        OUT_DIR.mkdir(parents=True, exist_ok=True)
        BASELINE.write_text(BASELINE_HEADER + "".join(line + "\n" for line in missing), encoding="utf-8")
    problems = check_docs(missing, read_baseline())
    if args.check:
        for module, text in pages.items():
            page = OUT_DIR / f"{module}.md"
            old = page.read_text(encoding="utf-8") if page.is_file() else ""
            if old == text:
                continue
            diff = list(difflib.unified_diff(old.splitlines(), text.splitlines(), f"docs/api/{module}.md", "sources", lineterm=""))
            if skeleton(old) == skeleton(text):
                # Same symbols and comments; only this toolchain's spelling of declarations differs.
                print(f"api: docs/api/{module}.md spells {sum(1 for d in diff if d.startswith('+') and not d.startswith('+++'))} "
                      "declaration(s) as this toolchain does not. Not a problem.", file=sys.stderr)
                continue
            problems.append(f"docs/api/{module}.md is not what the sources give. Run scripts/render-api-docs.sh.")
            print("\n".join(diff[:60]), file=sys.stderr)
    else:
        OUT_DIR.mkdir(parents=True, exist_ok=True)
        for module, text in pages.items():
            (OUT_DIR / f"{module}.md").write_text(text, encoding="utf-8")
            print(f"docs/api/{module}.md")
    for problem in problems:
        print(f"api: {problem}", file=sys.stderr)
    if problems:
        print(f"api: {len(problems)} problem(s).", file=sys.stderr)
        return 1
    print(f"api: {sum(len(load(args.symbols, m)) for m in MODULES)} public symbols, {len(missing)} still on the undocumented list.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
