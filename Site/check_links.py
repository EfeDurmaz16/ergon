#!/usr/bin/env python3
"""Check a built site without the network.

    python3 Site/check_links.py              # checks Site/_site
    python3 Site/check_links.py --site DIR

Fails (exit 1) when:
- a link or image inside the site points to a file the build did not write,
- a link's #anchor is not an id on the target page,
- a link into the repository (the repo URL in site.json, blob or tree at its ref)
  names a path that does not exist in this checkout,
- an image is not a file of the site (no remote images),
- the CLI reference does not list exactly the synopsis lines of `ergon`'s usage text.

Other http(s) links are counted and not fetched.
"""

from __future__ import annotations

import argparse
import json
import posixpath
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

SITE_DIR = Path(__file__).resolve().parent
REPO_ROOT = SITE_DIR.parent


class _PageScan(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.ids: set[str] = set()
        self.links: list[tuple[str, str]] = []  # (kind, url)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if attrs.get("id"):
            self.ids.add(attrs["id"])
        if tag == "a" and attrs.get("name"):
            self.ids.add(attrs["name"])
        if tag == "a" and "href" in attrs:
            self.links.append(("link", attrs["href"] or ""))
        elif tag == "link" and "href" in attrs:
            self.links.append(("asset", attrs["href"] or ""))
        elif tag in ("img", "script", "source") and "src" in attrs:
            self.links.append(("image" if tag == "img" else "asset", attrs["src"] or ""))


def _scan(path: Path) -> _PageScan:
    scan = _PageScan()
    scan.feed(path.read_text(encoding="utf-8"))
    return scan


def check_site(site: Path, repo_root: Path, repo_url: str, repo_ref: str) -> tuple[list[str], dict[str, int]]:
    """Problems found in the built site, and counts of what was checked."""
    problems: list[str] = []
    counts = {"pages": 0, "internal": 0, "repo": 0, "external": 0}
    pages = {p.relative_to(site).as_posix(): _scan(p) for p in sorted(site.rglob("*.html"))}
    counts["pages"] = len(pages)
    repo_prefixes = tuple(f"{repo_url.rstrip('/')}/{kind}/{repo_ref}/" for kind in ("blob", "tree"))

    for page, scan in pages.items():
        for kind, url in scan.links:
            where = f"{page}: {url or '(empty)'}"
            parts = urlsplit(url)
            if url.startswith(repo_prefixes):
                counts["repo"] += 1
                path = unquote(parts.path.split(f"/{repo_ref}/", 1)[1])
                if kind == "image":
                    problems.append(f"{where}: image is not part of the site")
                elif not path or not (repo_root / path).exists():
                    problems.append(f"{where}: {path} does not exist in the repository")
                continue
            if parts.scheme in ("http", "https"):
                counts["external"] += 1
                if kind == "image":
                    problems.append(f"{where}: remote image; images must be files of the site")
                continue
            if parts.scheme == "mailto":
                continue
            if parts.scheme or url.startswith("//"):
                problems.append(f"{where}: unsupported link")
                continue
            if not url or url.startswith("/"):
                problems.append(f"{where}: empty or absolute link")
                continue
            counts["internal"] += 1
            if parts.path:
                target = posixpath.normpath(posixpath.join(posixpath.dirname(page), unquote(parts.path)))
                if target == ".." or target.startswith("../") or not (site / target).is_file():
                    problems.append(f"{where}: {target} is not a file of the site")
                    continue
            else:
                target = page
            if parts.fragment:
                if target not in pages:
                    problems.append(f"{where}: anchor on a file that is not a page")
                elif unquote(parts.fragment) not in pages[target].ids:
                    problems.append(f"{where}: no id \"{parts.fragment}\" in {target}")
    return problems, counts


def usage_synopsis(swift_source: str) -> list[str]:
    """The synopsis lines of `let usage = \"\"\"...`: from `usage:` to the first blank line."""
    match = re.search(r'let usage = """\n(.*?)\n\s*"""', swift_source, re.S)
    if not match:
        return []
    lines, started = [], False
    for line in match.group(1).split("\n"):
        if line.strip() == "usage:":
            started = True
        elif started:
            if not line.strip():
                break
            lines.append(" ".join(line.split()))
    return lines


def page_synopsis(markdown: str) -> list[str]:
    """Lines of the ```usage blocks in the CLI reference."""
    lines = []
    for block in re.findall(r"^```usage[ \t]*\n(.*?)^```[ \t]*$", markdown, re.S | re.M):
        lines.extend(" ".join(line.split()) for line in block.split("\n") if line.strip())
    return lines


def check_cli(repo_root: Path, cli: dict) -> list[str]:
    source = repo_root / cli["usage"]
    expected = usage_synopsis(source.read_text(encoding="utf-8"))
    if not expected:
        return [f"{cli['usage']}: no usage text found"]
    shown = page_synopsis((repo_root / cli["page"]).read_text(encoding="utf-8"))
    problems = [f"{cli['page']}: missing usage line: {line}" for line in expected if line not in shown]
    problems += [f"{cli['page']}: not in the usage text of ergon: {line}" for line in shown if line not in expected]
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check links, anchors and images of the built site.")
    parser.add_argument("--site", type=Path, default=SITE_DIR / "_site", help="built site (default: Site/_site)")
    args = parser.parse_args(argv)
    config = json.loads((SITE_DIR / "site.json").read_text(encoding="utf-8"))
    if not (args.site / "index.html").is_file():
        print(f"{args.site} has no index.html. Run python3 Site/build.py first.", file=sys.stderr)
        return 1
    problems, counts = check_site(args.site, REPO_ROOT, config["repo"]["url"], config["repo"]["ref"])
    if config.get("cli"):
        problems += check_cli(REPO_ROOT, config["cli"])
    for problem in problems:
        print(problem, file=sys.stderr)
    print(
        f"Checked {counts['pages']} pages: {counts['internal']} links inside the site, "
        f"{counts['repo']} into the repository, {counts['external']} external links not fetched. "
        f"{len(problems)} problem(s)."
    )
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
