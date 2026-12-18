#!/usr/bin/env python3
"""Build the Ergon documentation site from the repository's Markdown.

Python 3 standard library only, no network.

    python3 Site/build.py              # writes Site/_site
    python3 Site/build.py --out DIR    # writes DIR instead

Site/site.json names the pages, their order in the navigation, the asset
folders to copy and the repository URL that links into the repository use.
"""

from __future__ import annotations

import argparse
import html
import json
import posixpath
import re
import shutil
import string
import sys
import unicodedata
from pathlib import Path
from urllib.parse import quote, urlsplit

SITE_DIR = Path(__file__).resolve().parent
REPO_ROOT = SITE_DIR.parent
CONFIG_PATH = SITE_DIR / "site.json"
DEFAULT_OUT = SITE_DIR / "_site"
# A folder holding this file was written by this script and may be replaced.
MARKER = ".ergon-site"

# ---------------------------------------------------------------------------
# Markdown: a GFM subset. Block structure first, then inlines.
# ---------------------------------------------------------------------------

ASCII_PUNCT = set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

FENCE_RE = re.compile(r"^( {0,3})(`{3,}|~{3,})(.*)$")
HEADING_RE = re.compile(r"^ {0,3}(#{1,6})(?=[ \t]|$)[ \t]*(.*?)(?:[ \t]+#+)?[ \t]*$")
HR_RE = re.compile(r"^ {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$")
QUOTE_RE = re.compile(r"^ {0,3}> ?(.*)$")
BULLET_RE = re.compile(r"^( {0,3})([-*+])(?:( +)(.*)|$)")
ORDERED_RE = re.compile(r"^( {0,3})(\d{1,9})([.)])(?:( +)(.*)|$)")
TABLE_DELIM_RE = re.compile(r"^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$")


def escape(text: str) -> str:
    """Escape for an attribute value."""
    return html.escape(text, quote=True)


def escape_text(text: str) -> str:
    """Escape for element content."""
    return html.escape(text, quote=False)


def strip_tags(fragment: str) -> str:
    """The text a reader sees in an HTML fragment."""
    return html.unescape(re.sub(r"<[^>]+>", "", fragment))


def slugify(text: str) -> str:
    """GitHub's heading anchor: lowercase, drop punctuation, spaces become hyphens."""
    slug = re.sub(r"[^\w\- ]", "", text.strip().lower())
    return slug.replace(" ", "-")


def _is_space(ch: str) -> bool:
    return ch.isspace()


def _is_punct(ch: str) -> bool:
    return ch in ASCII_PUNCT or unicodedata.category(ch).startswith(("P", "S"))


class _Delim:
    """A run of * or _ that may open or close emphasis."""

    def __init__(self, char: str, count: int, before: str, after: str) -> None:
        left = not _is_space(after) and (not _is_punct(after) or _is_space(before) or _is_punct(before))
        right = not _is_space(before) and (not _is_punct(before) or _is_space(after) or _is_punct(after))
        if char == "*":
            self.can_open, self.can_close = left, right
        else:
            self.can_open = left and (not right or _is_punct(before))
            self.can_close = right and (not left or _is_punct(after))
        self.char, self.count, self.orig = char, count, count
        self.opens: list[str] = []
        self.closes: list[str] = []
        self.active = True

    def render(self) -> str:
        return "".join(self.closes) + self.char * self.count + "".join(self.opens)


def _find_backticks(text: str, start: int, run: int) -> int:
    """Index of the next backtick run of exactly `run` characters, or -1."""
    i = start
    while True:
        j = text.find("`", i)
        if j < 0:
            return -1
        k = j
        while k < len(text) and text[k] == "`":
            k += 1
        if k - j == run:
            return j
        i = k


def _unescape_backslashes(text: str) -> str:
    return re.sub(r"\\([!-/:-@\[-`{-~])", r"\1", text)


def _parse_link(text: str, i: int):
    """Parse `[label](destination "title")` starting at text[i] == '['."""
    n, depth, j = len(text), 0, i
    while j < n:
        c = text[j]
        if c == "\\":
            j += 2
            continue
        if c == "`":
            run = 1
            while j + run < n and text[j + run] == "`":
                run += 1
            close = _find_backticks(text, j + run, run)
            j = close + run if close >= 0 else j + run
            continue
        if c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
            if depth == 0:
                break
        j += 1
    if j >= n:
        return None
    label, k = text[i + 1 : j], j + 1
    if k >= n or text[k] != "(":
        return None
    k += 1
    while k < n and text[k] in " \t\n":
        k += 1
    if k < n and text[k] == "<":
        end = text.find(">", k)
        if end < 0:
            return None
        dest, k = text[k + 1 : end], end + 1
    else:
        start, parens = k, 0
        while k < n and not text[k].isspace():
            ch = text[k]
            if ch == "\\" and k + 1 < n:
                k += 2
                continue
            if ch == "(":
                parens += 1
            elif ch == ")":
                if parens == 0:
                    break
                parens -= 1
            k += 1
        dest = text[start:k]
    while k < n and text[k] in " \t\n":
        k += 1
    title = None
    if k < n and text[k] in "\"'":
        end = text.find(text[k], k + 1)
        if end < 0:
            return None
        title, k = text[k + 1 : end], end + 1
        while k < n and text[k] in " \t\n":
            k += 1
    if k >= n or text[k] != ")":
        return None
    return label, _unescape_backslashes(dest), title, k + 1


def render_inline(text: str, resolve) -> str:
    nodes: list = []
    buf: list[str] = []

    def flush() -> None:
        if buf:
            nodes.append(escape_text("".join(buf)))
            buf.clear()

    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "\\" and i + 1 < n and text[i + 1] in ASCII_PUNCT:
            buf.append(text[i + 1])
            i += 2
            continue
        if c == "\\" and i + 1 < n and text[i + 1] == "\n":
            flush()
            nodes.append("<br>\n")
            i += 2
            continue
        if c == "`":
            run = 1
            while i + run < n and text[i + run] == "`":
                run += 1
            close = _find_backticks(text, i + run, run)
            if close < 0:
                buf.append("`" * run)
                i += run
                continue
            code = text[i + run : close].replace("\n", " ")
            if len(code) > 1 and code[0] == " " and code[-1] == " " and code.strip(" "):
                code = code[1:-1]
            flush()
            nodes.append(f"<code>{escape_text(code)}</code>")
            i = close + run
            continue
        if c == "!" and text.startswith("[", i + 1):
            parsed = _parse_link(text, i + 1)
            if parsed:
                label, dest, title, end = parsed
                flush()
                alt = strip_tags(render_inline(label, resolve))
                title_attr = f' title="{escape(title)}"' if title else ""
                src = escape(resolve(dest, True))
                nodes.append(f'<img src="{src}" alt="{escape(alt)}"{title_attr} loading="lazy" decoding="async">')
                i = end
                continue
        if c == "[":
            parsed = _parse_link(text, i)
            if parsed:
                label, dest, title, end = parsed
                flush()
                title_attr = f' title="{escape(title)}"' if title else ""
                href = escape(resolve(dest, False))
                nodes.append(f'<a href="{href}"{title_attr}>{render_inline(label, resolve)}</a>')
                i = end
                continue
        if c == "<":
            auto = re.match(r"<(https?://[^\s<>]+)>", text[i:])
            if auto:
                flush()
                url = auto.group(1)
                nodes.append(f'<a href="{escape(url)}">{escape_text(url)}</a>')
                i += auto.end()
                continue
        if c in "*_":
            j = i
            while j < n and text[j] == c:
                j += 1
            flush()
            nodes.append(_Delim(c, j - i, text[i - 1] if i else " ", text[j] if j < n else " "))
            i = j
            continue
        if c == "\n":
            trailing = len(buf) - len("".join(buf).rstrip(" "))
            if trailing:
                del buf[-trailing:]
            flush()
            nodes.append("<br>\n" if trailing >= 2 else "\n")
            i += 1
            continue
        buf.append(c)
        i += 1
    flush()
    _match_emphasis(nodes)
    return "".join(node if isinstance(node, str) else node.render() for node in nodes)


def _match_emphasis(nodes: list) -> None:
    """CommonMark's delimiter matching, without links (they are already atoms)."""
    delims = [k for k, node in enumerate(nodes) if isinstance(node, _Delim)]
    for pos, ci in enumerate(delims):
        closer = nodes[ci]
        while closer.can_close and closer.count:
            found = None
            for oi in reversed(delims[:pos]):
                cand = nodes[oi]
                if not (cand.active and cand.can_open and cand.count and cand.char == closer.char):
                    continue
                both = cand.can_close or closer.can_open
                if both and (cand.orig + closer.orig) % 3 == 0 and not (cand.orig % 3 == 0 and closer.orig % 3 == 0):
                    continue
                found = oi
                break
            if found is None:
                break
            opener = nodes[found]
            use = 2 if opener.count >= 2 and closer.count >= 2 else 1
            tag = "strong" if use == 2 else "em"
            opener.count -= use
            closer.count -= use
            opener.opens.insert(0, f"<{tag}>")
            closer.closes.append(f"</{tag}>")
            for mid in delims:
                if found < mid < ci:
                    nodes[mid].active = False


class _Block:
    def __init__(self, kind: str, html_text: str) -> None:
        self.kind, self.html = kind, html_text


class _Context:
    def __init__(self, resolve) -> None:
        self.resolve = resolve
        self.used: dict[str, int] = {}
        self.headings: list[tuple[int, str, str]] = []

    def anchor(self, text: str) -> str:
        base = slugify(text) or "section"
        if base not in self.used:
            self.used[base] = 0
            return base
        while True:
            self.used[base] += 1
            candidate = f"{base}-{self.used[base]}"
            if candidate not in self.used:
                self.used[candidate] = 0
                return candidate


def _list_marker(line: str):
    """(kind, key, start, content offset, first content) for a list item line."""
    m = BULLET_RE.match(line)
    if m and not HR_RE.match(line):
        indent, marker, spaces, rest = m.group(1), m.group(2), m.group(3), m.group(4)
        kind, key, start = "ul", marker, None
    else:
        m = ORDERED_RE.match(line)
        if not m:
            return None
        indent, number, delim, spaces, rest = m.groups()
        marker = number + delim
        kind, key, start = "ol", delim, int(number)
    if spaces is None:
        return kind, key, start, len(indent) + len(marker) + 1, ""
    width = len(spaces) if len(spaces) <= 4 else 1
    first = rest if len(spaces) <= 4 else spaces[1:] + rest
    return kind, key, start, len(indent) + len(marker) + width, first


def _interrupts_paragraph(line: str) -> bool:
    if FENCE_RE.match(line) or HEADING_RE.match(line) or HR_RE.match(line) or QUOTE_RE.match(line):
        return True
    marker = _list_marker(line)
    if marker is None or not marker[4].strip():
        return False
    return marker[0] == "ul" or marker[2] == 1


def _split_row(line: str) -> list[str]:
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith("\\|"):
        s = s[:-1]
    cells, cur, k = [], [], 0
    while k < len(s):
        ch = s[k]
        if ch == "\\" and k + 1 < len(s):
            # GFM: \| is a literal pipe in a cell, also inside a code span.
            cur.append("|" if s[k + 1] == "|" else s[k : k + 2])
            k += 2
            continue
        if ch == "|":
            cells.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
        k += 1
    cells.append("".join(cur).strip())
    return cells


def _inside_open_fence(lines: list[str]) -> bool:
    fence = None
    for line in lines:
        m = FENCE_RE.match(line)
        if not m:
            continue
        if fence is None:
            fence = m.group(2)[0]
        elif m.group(2)[0] == fence and not m.group(3).strip():
            fence = None
    return fence is not None


def _parse_blocks(lines: list[str], ctx: _Context) -> tuple[list[_Block], bool]:
    """Blocks of a container, and whether a blank line separated two of them."""
    blocks: list[_Block] = []
    blank_between = pending_blank = False
    i, n = 0, len(lines)
    while i < n:
        line = lines[i]
        if not line.strip():
            pending_blank = bool(blocks)
            i += 1
            continue
        if pending_blank:
            blank_between, pending_blank = True, False

        fence = FENCE_RE.match(line)
        if fence and not (fence.group(2)[0] == "`" and "`" in fence.group(3)):
            indent, marks, info = len(fence.group(1)), fence.group(2), fence.group(3).strip()
            closing = re.compile(r"^ {0,3}" + re.escape(marks[0]) + "{" + str(len(marks)) + r",}[ \t]*$")
            body = []
            i += 1
            while i < n:
                if closing.match(lines[i]):
                    i += 1
                    break
                text, k = lines[i], 0
                while k < indent and k < len(text) and text[k] == " ":
                    k += 1
                body.append(text[k:])
                i += 1
            lang = info.split()[0] if info else ""
            cls = f' class="language-{escape(lang)}"' if lang else ""
            code = "".join(part + "\n" for part in body)
            blocks.append(_Block("code", f"<pre><code{cls}>{escape_text(code)}</code></pre>"))
            continue

        heading = HEADING_RE.match(line)
        if heading:
            level = len(heading.group(1))
            inner = render_inline(heading.group(2).strip(), ctx.resolve)
            text = strip_tags(inner)
            anchor = ctx.anchor(text)
            ctx.headings.append((level, anchor, text))
            blocks.append(_Block("heading", f'<h{level} id="{anchor}">{inner}</h{level}>'))
            i += 1
            continue

        if HR_RE.match(line):
            blocks.append(_Block("hr", "<hr>"))
            i += 1
            continue

        if QUOTE_RE.match(line):
            quoted = []
            while i < n:
                m = QUOTE_RE.match(lines[i])
                if m:
                    quoted.append(m.group(1))
                elif lines[i].strip() and quoted and quoted[-1].strip() and not _interrupts_paragraph(lines[i]):
                    quoted.append(lines[i])
                else:
                    break
                i += 1
            inner_blocks, _ = _parse_blocks(quoted, ctx)
            blocks.append(_Block("quote", "<blockquote>\n" + _render(inner_blocks, False) + "\n</blockquote>"))
            continue

        marker = _list_marker(line)
        if marker:
            i, block = _parse_list(lines, i, marker, ctx)
            blocks.append(block)
            continue

        if "|" in line and i + 1 < n and "|" in lines[i + 1] and TABLE_DELIM_RE.match(lines[i + 1]):
            header, delims = _split_row(line), _split_row(lines[i + 1])
            if len(header) == len(delims):
                i += 2
                rows = []
                while i < n and lines[i].strip() and "|" in lines[i] and not _interrupts_paragraph(lines[i]):
                    rows.append(_split_row(lines[i]))
                    i += 1
                blocks.append(_Block("table", _render_table(header, delims, rows, ctx)))
                continue

        para = [line.lstrip()]
        i += 1
        while i < n and lines[i].strip() and not _interrupts_paragraph(lines[i]):
            para.append(lines[i].lstrip())
            i += 1
        blocks.append(_Block("paragraph", render_inline("\n".join(para).rstrip(), ctx.resolve)))
    return blocks, blank_between


def _parse_list(lines: list[str], i: int, first, ctx: _Context) -> tuple[int, _Block]:
    kind, key, start = first[0], first[1], first[2]
    n, items, loose = len(lines), [], False
    marker = first
    while True:
        offset, item = marker[3], [marker[4]]
        i += 1
        while i < n:
            line = lines[i]
            if not line.strip():
                item.append("")
            elif len(line) - len(line.lstrip(" ")) >= offset:
                item.append(line[offset:])
            elif item[-1].strip() and not _interrupts_paragraph(line) and not _inside_open_fence(item):
                item.append(line.strip())  # lazy continuation of a paragraph
            else:
                break
            i += 1
        trailing = 0
        while len(item) > 1 and not item[-1].strip():
            item.pop()
            trailing += 1
        i -= trailing  # blank lines after the item belong to the container
        item_blocks, blank_inside = _parse_blocks(item, ctx)
        loose = loose or blank_inside
        items.append(item_blocks)
        j = i
        while j < n and not lines[j].strip():
            j += 1
        nxt = _list_marker(lines[j]) if j < n else None
        if not nxt or nxt[0] != kind or nxt[1] != key:
            break
        loose = loose or j > i
        i, marker = j, nxt
    start_attr = f' start="{start}"' if kind == "ol" and start != 1 else ""
    body = "\n".join(f"<li>{_render(blocks, not loose)}</li>" for blocks in items)
    return i, _Block("list", f"<{kind}{start_attr}>\n{body}\n</{kind}>")


def _render_table(header: list[str], delims: list[str], rows: list[list[str]], ctx: _Context) -> str:
    aligns = []
    for cell in delims:
        cell = cell.strip()
        if cell.startswith(":") and cell.endswith(":"):
            aligns.append("center")
        elif cell.endswith(":"):
            aligns.append("right")
        elif cell.startswith(":"):
            aligns.append("left")
        else:
            aligns.append(None)

    def cell_html(tag: str, text: str, align) -> str:
        style = f' style="text-align: {align}"' if align else ""
        return f"<{tag}{style}>{render_inline(text, ctx.resolve)}</{tag}>"

    width = len(header)
    head = "".join(cell_html("th", text, aligns[k]) for k, text in enumerate(header))
    body = []
    for row in rows:
        row = (row + [""] * width)[:width]
        body.append("<tr>" + "".join(cell_html("td", text, aligns[k]) for k, text in enumerate(row)) + "</tr>")
    tbody = "\n<tbody>\n" + "\n".join(body) + "\n</tbody>" if body else ""
    return f'<div class="table-wrap">\n<table>\n<thead>\n<tr>{head}</tr>\n</thead>{tbody}\n</table>\n</div>'


def _render(blocks: list[_Block], tight: bool) -> str:
    parts = []
    for block in blocks:
        if block.kind == "paragraph":
            parts.append(block.html if tight else f"<p>{block.html}</p>")
        else:
            parts.append(block.html)
    return "\n".join(parts)


def _expand_leading_tabs(line: str) -> str:
    return re.sub(r"^[ \t]+", lambda m: m.group(0).expandtabs(4), line)


def render_markdown(text: str, resolve=None) -> tuple[str, list[tuple[int, str, str]]]:
    """HTML for a Markdown document, and its headings as (level, anchor, text)."""
    ctx = _Context(resolve or (lambda url, is_image: url))
    lines = [_expand_leading_tabs(line) for line in text.replace("\r\n", "\n").split("\n")]
    blocks, _ = _parse_blocks(lines, ctx)
    return _render(blocks, False), ctx.headings


# ---------------------------------------------------------------------------
# Links between pages, into the repository, and to assets.
# ---------------------------------------------------------------------------


class Linker:
    """Rewrites a link written in a source file to a link that works in the site.

    - a link to a Markdown file that is a page of the site goes to its .html page,
    - a link into an asset folder (docs/images) goes to the copied file,
    - a link to any other file or folder of the repository goes to the repository
      on GitHub at the configured ref (blob for a file, tree for a folder),
    - a link that resolves to nothing is kept as written and reported; the link
      check then fails on it.
    External links, mailto links and in-page anchors are kept as written.
    """

    def __init__(self, repo_root: Path, config: dict, warnings: list[str]) -> None:
        self.repo_root = repo_root
        self.repo_url = config["repo"]["url"].rstrip("/")
        self.repo_ref = config["repo"]["ref"]
        self.pages = {page["source"]: page["output"] for page in config["pages"]}
        self.assets = sorted(config.get("assets", {}).items(), key=lambda kv: -len(kv[0]))
        self.warnings = warnings

    def repo_link(self, path: str, fragment: str = "") -> str:
        kind = "tree" if (self.repo_root / path).is_dir() else "blob"
        return f"{self.repo_url}/{kind}/{self.repo_ref}/{quote(path)}{fragment}"

    def resolve(self, source: str, output: str, url: str, is_image: bool) -> str:
        parts = urlsplit(url)
        if parts.scheme or url.startswith("//") or url.startswith("#") or not url:
            return url
        if url.startswith("/"):
            self.warnings.append(f"{source}: {url}: absolute paths are not supported")
            return url
        path, _, frag = url.partition("#")
        fragment = f"#{frag}" if frag else ""
        target = posixpath.normpath(posixpath.join(posixpath.dirname(source), path))
        if target == ".." or target.startswith("../"):
            self.warnings.append(f"{source}: {url}: points outside the repository")
            return url
        here = posixpath.dirname(output) or "."
        if target in self.pages:
            return posixpath.relpath(self.pages[target], here) + fragment
        for src_dir, out_dir in self.assets:
            if target.startswith(src_dir.rstrip("/") + "/"):
                copied = out_dir.rstrip("/") + target[len(src_dir.rstrip("/")) :]
                return posixpath.relpath(copied, here) + fragment
        if (self.repo_root / target).exists():
            if is_image:
                self.warnings.append(f"{source}: {url}: image is outside the asset folders")
            return self.repo_link(target, fragment)
        self.warnings.append(f"{source}: {url}: no such file in the repository")
        return url


# ---------------------------------------------------------------------------
# Pages
# ---------------------------------------------------------------------------


def load_config(path: Path = CONFIG_PATH) -> dict:
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def _nav_html(config: dict, current: str | None) -> str:
    groups: list[tuple[str, list[dict]]] = []
    for page in config["pages"]:
        if not page.get("nav"):
            continue
        if not groups or groups[-1][0] != page["group"]:
            groups.append((page["group"], []))
        groups[-1][1].append(page)
    out = []
    for title, pages in groups:
        links = []
        for page in pages:
            mark = ' aria-current="page"' if page["output"] == current else ""
            links.append(f'<li><a href="{escape(page["output"])}"{mark}>{escape(page["nav"])}</a></li>')
        out.append(
            f'<div class="nav-group">\n<p class="nav-group-title">{escape(title)}</p>\n'
            f'<ul class="nav-list">\n' + "\n".join(links) + "\n</ul>\n</div>"
        )
    return "\n".join(out)


def _pager_html(config: dict, current: str) -> str:
    pages = [page for page in config["pages"] if page.get("nav")]
    outputs = [page["output"] for page in pages]
    if current not in outputs:
        return ""
    k = outputs.index(current)
    links = []
    if k > 0:
        prev = pages[k - 1]
        links.append(
            f'<a class="prev" rel="prev" href="{escape(prev["output"])}"><span>Previous</span>{escape(prev["nav"])}</a>'
        )
    if k + 1 < len(pages):
        nxt = pages[k + 1]
        links.append(
            f'<a class="next" rel="next" href="{escape(nxt["output"])}"><span>Next</span>{escape(nxt["nav"])}</a>'
        )
    return '<nav class="pager" aria-label="Previous and next page">\n' + "\n".join(links) + "\n</nav>" if links else ""


def _description(body: str, fallback: str) -> str:
    match = re.search(r"<p>(.*?)</p>", body, re.S)
    text = " ".join(strip_tags(match.group(1)).split()) if match else fallback
    if len(text) > 160:
        text = text[:157].rsplit(" ", 1)[0] + "..."
    return text


def _prepare_out(out_dir: Path) -> None:
    if out_dir.exists():
        if any(out_dir.iterdir()) and not (out_dir / MARKER).exists():
            raise SystemExit(f"{out_dir} is not empty and was not written by Site/build.py; not replacing it.")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)


def usage_groups(swift_source: str) -> dict[str, list[str]]:
    """The synopsis of `let usage = \"\"\"...`, from `usage:` to the first blank line, grouped by
    command: the word after `ergon`. A continuation line belongs to the command above it."""
    match = re.search(r'let usage = """\n(.*?)\n\s*"""', swift_source, re.S)
    groups: dict[str, list[str]] = {}
    if not match:
        return groups
    started, current = False, None
    for line in match.group(1).split("\n"):
        if line.strip() == "usage:":
            started = True
        elif started:
            if not line.strip():
                break
            line = line[2:] if line.startswith("  ") else line
            words = line.split()
            if words[0] == "ergon" and len(words) > 1:
                current = words[1]
            if current:
                groups.setdefault(current, []).append(line.rstrip())
    return groups


USAGE_BLOCK = re.compile(r"^```usage[ \t]*\n(.*?)^```[ \t]*$", re.S | re.M)


def block_commands(block: str) -> list[str]:
    """The commands a ```usage block is about, in order."""
    commands: list[str] = []
    for line in block.split("\n"):
        words = line.split()
        if len(words) > 1 and words[0] == "ergon" and words[1] not in commands:
            commands.append(words[1])
    return commands


def fill_usage(markdown: str, groups: dict[str, list[str]]) -> str:
    """Replace the lines of each ```usage block with what `ergon` prints today for the commands
    the block names, so an option added to the CLI shows up without an edit to the page."""

    def fill(match: re.Match) -> str:
        lines = [line for command in block_commands(match.group(1)) for line in groups.get(command, [])]
        return "```usage\n" + ("\n".join(lines) + "\n" if lines else match.group(1)) + "```"

    return USAGE_BLOCK.sub(fill, markdown)


def build(config: dict, repo_root: Path, out_dir: Path, site_dir: Path = SITE_DIR) -> list[str]:
    """Write the site to out_dir. Returns warnings about links that do not resolve."""
    warnings: list[str] = []
    outputs = [page["output"] for page in config["pages"]]
    duplicates = sorted({o for o in outputs if outputs.count(o) > 1})
    if duplicates:
        raise SystemExit(f"site.json: two pages write {', '.join(duplicates)}")
    for page in config["pages"]:
        if not (repo_root / page["source"]).is_file():
            raise SystemExit(f"site.json: {page['source']} does not exist")

    _prepare_out(out_dir)
    for src_dir, dest in config.get("assets", {}).items():
        shutil.copytree(repo_root / src_dir, out_dir / dest)
    shutil.copyfile(site_dir / "style.css", out_dir / "style.css")
    shutil.copyfile(site_dir / "search.js", out_dir / "search.js")
    search: list[dict] = []
    layout = string.Template((site_dir / "layout.html").read_text(encoding="utf-8"))
    linker = Linker(repo_root, config, warnings)

    for page in config["pages"]:
        source, output = page["source"], page["output"]
        text = (repo_root / source).read_text(encoding="utf-8")
        cli = config.get("cli")
        if cli and source == cli["page"]:
            text = fill_usage(text, usage_groups((repo_root / cli["usage"]).read_text(encoding="utf-8")))
        if source.endswith(".md"):
            body, headings = render_markdown(
                text, lambda url, is_image, s=source, o=output: linker.resolve(s, o, url, is_image)
            )
            h1 = next((h[2] for h in headings if h[0] == 1), None)
            title = f"{h1 or page.get('nav') or 'Ergon'} · Ergon"
        else:
            body = text.replace("<!-- sitemap -->", _nav_html(config, None))
            title = page.get("title", "Ergon")
        is_home = not page.get("nav")
        search += search_entries(output, title.removesuffix(" · Ergon"), body)
        nav = _nav_html(config, output)
        page_html = layout.substitute(
            title=escape(title),
            description=escape(page.get("description") or _description(body, title)),
            body_class="home" if is_home else "doc",
            nav_mobile="" if is_home else f'<details class="nav-mobile">\n<summary>Contents</summary>\n<nav aria-label="Documentation">\n{nav}\n</nav>\n</details>',
            nav_side="" if is_home else f'<nav class="nav-side" aria-label="Documentation">\n{nav}\n</nav>',
            body=body,
            pager="" if is_home else _pager_html(config, output),
            source_url=escape(linker.repo_link(source)),
            source_path=escape(source),
            repo_url=escape(linker.repo_url),
        )
        target = out_dir / output
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(page_html, encoding="utf-8")

    # A script, not JSON to fetch, so search also works when the site is opened from a folder.
    index = json.dumps(search, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
    (out_dir / "search-index.js").write_text(f"window.ERGON_SEARCH = {index};\n", encoding="utf-8")
    (out_dir / MARKER).write_text("Written by Site/build.py. Safe to delete.\n", encoding="utf-8")
    return warnings


_SECTION = re.compile(r'<h([123]) id="([^"]+)">(.*?)</h\1>', re.S)


def search_entries(output: str, title: str, body: str) -> list[dict]:
    """One entry for each heading of a page: where it is, and the text under it.

    Text before the first heading belongs to the page itself. Code blocks are left in,
    since a command or a flag is often what is searched for.
    """
    entries = []
    matches = list(_SECTION.finditer(body))
    edges = [(None, title, 0)] + [(m.group(2), strip_tags(m.group(3)), m.end()) for m in matches]
    for index, (anchor, heading, start) in enumerate(edges):
        end = matches[index].start() if index < len(matches) else len(body)
        # A space for each tag, so the last word of one block and the first of the next stay apart.
        text = " ".join(html.unescape(re.sub(r"<[^>]+>", " ", body[start:end])).split())
        heading = html.unescape(heading)
        if anchor is None and not text:
            continue
        entries.append({"u": output + (f"#{anchor}" if anchor else ""), "t": title, "h": heading, "x": text})
    return entries


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build the Ergon documentation site.")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="output folder (default: Site/_site)")
    args = parser.parse_args(argv)
    config = load_config()
    warnings = build(config, REPO_ROOT, args.out.resolve())
    for warning in warnings:
        print(f"warning: {warning}", file=sys.stderr)
    print(f"Built {len(config['pages'])} pages into {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
