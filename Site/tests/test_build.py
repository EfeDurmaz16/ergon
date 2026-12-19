"""One test per way the site build can break. Run: python3 -m unittest discover Site/tests"""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
SITE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SITE))

import api  # noqa: E402
import build  # noqa: E402
import demo  # noqa: E402
import guides  # noqa: E402
import check_links  # noqa: E402

REPO_URL = "https://example.test/ergon"


def make_repo(root: Path, files: dict[str, str]) -> None:
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


def site_config(*sources: str) -> dict:
    return {
        "repo": {"url": REPO_URL, "ref": "main"},
        "assets": {"docs/images": "images"},
        "pages": [
            {"source": s, "output": Path(s).stem + ".html", "nav": Path(s).stem, "group": "Docs"} for s in sources
        ],
    }


class RendererTests(unittest.TestCase):
    def test_table_keeps_alignment_and_an_escaped_pipe_inside_code(self):
        html, _ = build.render_markdown(
            "| Input | `--limit` |\n| --- | ---: |\n| `String` | `unit='hours\\|minutes'` |\n"
        )
        self.assertIn('<div class="table-wrap">', html)
        self.assertIn("<th>Input</th>", html)
        self.assertIn('<th style="text-align: right"><code>--limit</code></th>', html)
        self.assertIn("<td><code>String</code></td>", html)
        self.assertIn("<code>unit='hours|minutes'</code>", html)

    def test_nested_list_stays_inside_its_parent_item(self):
        html, _ = build.render_markdown("- one\n  - inner\n- two\n")
        self.assertEqual(
            html.replace("\n", ""),
            "<ul><li>one<ul><li>inner</li></ul></li><li>two</li></ul>",
        )

    def test_code_fence_escapes_markup_and_keeps_its_language(self):
        html, _ = build.render_markdown('```swift\nif a < b && c > d { print("<b>") }\n```\n')
        self.assertEqual(
            html,
            '<pre><code class="language-swift">if a &lt; b &amp;&amp; c &gt; d { print("&lt;b&gt;") }\n</code></pre>',
        )

    def test_heading_ids_match_github_anchors(self):
        # The docs link to these anchors, as GitHub writes them.
        html, headings = build.render_markdown(
            "## 1. Install the `ergon` command\n## Codex and `tools/list_changed`\n## Writes\n## Writes\n"
        )
        self.assertEqual(
            [anchor for _, anchor, _ in headings],
            ["1-install-the-ergon-command", "codex-and-toolslist_changed", "writes", "writes-1"],
        )
        self.assertIn('<h2 id="codex-and-toolslist_changed">Codex and <code>tools/list_changed</code></h2>', html)


class SiteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.repo, self.out = self.root / "repo", self.root / "out"

    def tearDown(self):
        self.tmp.cleanup()

    def test_links_go_to_pages_assets_or_the_repository(self):
        make_repo(
            self.repo,
            {
                "docs/a.md": "# A\n\n[b](b.md#part) [tool](../Examples/tool.py) [folder](../Examples) "
                "[not a page](other.md) [web](https://example.com/x.md) ![shot](images/p.png)\n",
                "docs/b.md": "# B\n\n## Part\n",
                "docs/index.md": "# Home\n",
                "docs/other.md": "# Other\n",
                "docs/images/p.png": "png",
                "Examples/tool.py": "print()\n",
            },
        )
        warnings = build.build(site_config("docs/index.md", "docs/a.md", "docs/b.md"), self.repo, self.out)
        page = (self.out / "a.html").read_text(encoding="utf-8")
        self.assertEqual(warnings, [])
        self.assertIn('href="b.html#part"', page)
        self.assertIn(f'href="{REPO_URL}/blob/main/Examples/tool.py"', page)
        self.assertIn(f'href="{REPO_URL}/tree/main/Examples"', page)
        self.assertIn(f'href="{REPO_URL}/blob/main/docs/other.md"', page)
        self.assertIn('href="https://example.com/x.md"', page)
        self.assertIn('src="images/p.png"', page)
        self.assertTrue((self.out / "images" / "p.png").is_file())

    def test_checker_reports_a_missing_page_anchor_image_and_repository_path(self):
        make_repo(
            self.repo,
            {
                "docs/a.md": "# A\n\n[gone](gone.md) [anchor](b.md#nope) [ok](b.md#part) ![x](images/none.png)\n",
                "docs/b.md": "# B\n\n## Part\n",
                "docs/index.md": "# Home\n",
                "docs/images/p.png": "png",
            },
        )
        warnings = build.build(site_config("docs/index.md", "docs/a.md", "docs/b.md"), self.repo, self.out)
        self.assertEqual(warnings, ["docs/a.md: gone.md: no such file in the repository"])
        (self.out / "c.html").write_text(f'<a href="{REPO_URL}/blob/main/docs/gone.md">x</a>', encoding="utf-8")

        problems, _ = check_links.check_site(self.out, self.repo, REPO_URL, "main")
        self.assertEqual(len(problems), 4, problems)
        self.assertTrue(any("a.html: gone.md:" in p for p in problems))
        self.assertTrue(any('a.html: b.html#nope: no id "nope"' in p for p in problems))
        self.assertTrue(any("a.html: images/none.png:" in p for p in problems))
        self.assertTrue(any("c.html:" in p and "does not exist in the repository" in p for p in problems))

    def test_cli_reference_follows_the_usage_text(self):
        usage = (
            'let usage = """\nusage:\n  ergon scan [path]\n  ergon add <id> [--new-flag]\n'
            "            [--force]\n\n  scan  Read sources.\n\"\"\"\n"
        )
        page = "```usage\nergon add <id>\n```\n\n```usage\nergon invented [--flag]\n```\n"
        make_repo(self.repo, {"Support.swift": usage, "cli.md": page})
        # A new option reaches the page with no edit to it.
        filled = build.fill_usage(page, build.usage_groups(usage))
        self.assertIn("```usage\nergon add <id> [--new-flag]\n          [--force]\n```", filled)
        # A command without a section, and a section for no command, fail the check.
        problems = check_links.check_cli(self.repo, {"page": "cli.md", "usage": "Support.swift"})
        self.assertEqual(
            problems,
            ["cli.md: no usage block for: ergon scan", "cli.md: not a command of ergon: ergon invented"],
        )


if __name__ == "__main__":
    unittest.main()


class SearchTests(unittest.TestCase):
    def test_each_heading_is_one_entry_with_the_text_under_it(self):
        body = '<h1 id="t">Title</h1>\n<p>Intro &amp; more.</p>\n<h2 id="a-b">A <code>b</code></h2>\n<p>Under a.</p><pre><code>ergon log --since 2h</code></pre>'
        entries = build.search_entries("page.html", "Title", body)
        self.assertEqual(
            entries,
            [
                {"u": "page.html#t", "t": "Title", "h": "Title", "x": "Intro & more."},
                {"u": "page.html#a-b", "t": "Title", "h": "A b", "x": "Under a. ergon log --since 2h"},
            ],
        )

    def test_the_built_site_has_an_index_that_covers_every_page(self):
        import json, tempfile
        config = build.load_config()
        with tempfile.TemporaryDirectory() as out:
            out = Path(out) / "site"
            build.build(config, build.REPO_ROOT, out)
            script = (out / "search-index.js").read_text(encoding="utf-8")
            self.assertTrue(script.startswith("window.ERGON_SEARCH = ") and script.endswith(";\n"))
            entries = json.loads(script[len("window.ERGON_SEARCH = "):-2].replace("<\\/", "</"))
            pages = {entry["u"].split("#")[0] for entry in entries}
            self.assertEqual(pages, {page["output"] for page in config["pages"]})
            self.assertNotIn("</", script)
            self.assertTrue((out / "search.js").is_file())


class ApiTests(unittest.TestCase):
    def graph(self, folder: Path, symbols: list[dict]) -> None:
        for module in api.MODULES:
            own = symbols if module == "ErgonClient" else []
            (folder / f"{module}.symbols.json").write_text(__import__("json").dumps({"symbols": own}), encoding="utf-8")

    def symbol(self, kind: str, path: list[str], declaration: str, doc: str = "") -> dict:
        lines = [{"text": line} for line in doc.split("\n")] if doc else []
        return {"kind": {"identifier": kind}, "pathComponents": path, "declarationFragments": [{"spelling": declaration}], "docComment": {"lines": lines}}

    def test_a_public_symbol_without_a_comment_is_named_and_a_protocol_member_is_not(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.graph(Path(tmp), [
                self.symbol("swift.struct", ["Call"], "struct Call", "One call.\n\nMore."),
                self.symbol("swift.property", ["Call", "tool"], "var tool: String"),
                self.symbol("swift.init", ["Call", "init(from:)"], "init(from: any Decoder) throws"),
            ])
            missing = api.undocumented(Path(tmp))
            self.assertEqual(missing, ["ErgonClient\tvar Call.tool"])
            self.assertEqual(api.check_docs(missing, []), ["no doc comment: ErgonClient var Call.tool"])
            self.assertEqual(api.check_docs(missing, missing), [])
            page = api.render("ErgonClient", "About.", api.load(Path(tmp), "ErgonClient"))
            self.assertIn("## Call\n\n```swift\nstruct Call\n```\n\nOne call.\n\nMore.\n\n- `var tool: String`\n", page)
            self.assertNotIn("init(from", page)

    def test_the_list_of_undocumented_symbols_may_only_get_shorter(self):
        stale = ["ErgonClient\tvar Call.tool"]
        self.assertEqual(
            api.check_docs([], stale),
            ["documented or gone, so delete its line from docs/api/undocumented.txt: ErgonClient var Call.tool"],
        )

    def test_a_symbol_another_module_declares_is_left_to_that_modules_page(self):
        theirs = {"identifier": {"precise": "s:9ErgonCore7AIPauseO"}}
        ours = {"identifier": {"precise": "s:8ErgonMCP10CallLimitsV"}, "location": {"uri": "file:///x.swift"}}
        self.assertTrue(api.reexported(theirs, "ErgonMCP"))
        self.assertFalse(api.reexported(theirs | {"location": {"uri": "file:///x.swift"}}, "ErgonCore"))
        self.assertFalse(api.reexported(ours, "ErgonMCP"))

    def test_a_nested_type_is_named_the_same_by_every_toolchain(self):
        def symbol(spelling):
            return api.Symbol({"kind": {"identifier": "swift.property"}, "pathComponents": ["CallLimits", "reads"],
                               "declarationFragments": [{"spelling": spelling}]}, None)
        self.assertEqual(symbol("var reads: CallLimits.Rate?").declaration, "var reads: Rate?")
        self.assertEqual(symbol("var reads: Rate?").declaration, "var reads: Rate?")
        # Another type's nested type keeps its full name.
        self.assertEqual(symbol("var undo: Receipt.Undo").declaration, "var undo: Receipt.Undo")

    def test_a_conformance_shows_its_protocols_comment_only_on_the_protocol(self):
        def symbol(path):
            return api.Symbol({"kind": {"identifier": "swift.type.property"}, "pathComponents": path,
                               "docComment": {"lines": [{"text": "The fields of the encoded object."}]}}, None)
        self.assertEqual(symbol(["Array", "actionOutputFields"]).doc, "")
        self.assertEqual(symbol(["ActionOutputObject", "actionOutputFields"]).doc, "The fields of the encoded object.")

    def test_the_check_ignores_how_a_toolchain_spells_a_declaration_but_not_a_comment(self):
        page = "## Recorder\n\n```swift\nfinal class Recorder\n```\n\n- `init(_ c: (_ r: String) -> Bool)`  \n  Makes one.\n- On `Int` (Swift): `static func f() -> `Self`?`\n"
        respelled = page.replace("(_ r: String)", "(String)").replace("`Self`?", "Int?")
        self.assertEqual(api.skeleton(page), api.skeleton(respelled))
        self.assertNotEqual(api.skeleton(page), api.skeleton(page.replace("Makes one.", "Makes two.")))
        self.assertNotEqual(api.skeleton(page), api.skeleton(page.replace("On `Int`", "On `Bool`")))
        self.assertNotEqual(api.skeleton(page), api.skeleton(page + "- `var extra: Int`\n"))

    def test_a_property_wrappers_projected_value_is_left_out(self):
        # Swift 6.3 lists `ReceiptUndo.$recorder` as public; 6.4 does not.
        self.assertTrue(api.projected({"pathComponents": ["ReceiptUndo", "$recorder"]}))
        self.assertFalse(api.projected({"pathComponents": ["ReceiptUndo", "recorder"]}))



class DemoTests(unittest.TestCase):
    def test_what_differs_between_runs_is_taken_out_and_results_are_kept(self):
        raw = (
            "== Scan /tmp/s/home/Timesheet\n[19\u2009/\u200967] ErgonMCP\n[Planning deferred tasks]\n"
            "/repo/Sources/X.swift:50:41: warning: result unused\n 50 |   await run()\n    |         `- warning: result unused\n\n[#NoUsage]: <https://docs.swift.org/x>\n"
            "[8/31] Compiling ErgonCore ContextToken.swift\n[0/10] Write sources\n"
            'Build complete! (20,41 sec)\n["Acme","Northwind"]\n'
            "Server: /tmp/s/home/Timesheet/.build/out/Products/Debug/Timesheet mcp\n--ergon-path /repo\n"
        )
        self.assertEqual(
            demo.normalize(raw, Path("/tmp/s/home"), Path("/repo")),
            ["== Scan ~/Timesheet", "", "Build complete!", '["Acme","Northwind"]', "Server: ~/Timesheet/.build/debug/Timesheet mcp", "--ergon-path ~/src/ergon"],
        )

    def test_the_committed_picture_is_drawn_from_the_committed_run(self):
        self.assertEqual(demo.main(["draw", "--check"]), 0)
        picture = demo.draw("$ ergon init\n== Scan <here>\n1/1 verified.\n")
        self.assertIn('<text class="cmd"', picture)
        self.assertIn("== Scan &lt;here&gt;", picture)
        self.assertIn('class="ok"', picture)


class GuideTests(unittest.TestCase):
    def test_the_committed_guides_are_what_their_sources_give(self):
        self.assertEqual(guides.main(["write", "--check"]), 0)

    def test_every_doctor_state_in_the_sources_has_a_section(self):
        page = guides.troubleshooting_page()
        ids = guides.known_ids()
        self.assertGreater(len(ids), 40)
        for state in ids:
            self.assertIn(f"### {state}\n", page)

    def test_a_table_cell_may_hold_a_pipe_in_code_and_a_fix_is_split_off(self):
        text = "| Name | Status | Meaning |\n|---|---|---|\n| `a_b` | warn | no grant for `x | y`. Fix: `ergon allow` |\n\nafter\n"
        self.assertEqual(guides.table_rows(text, "Name"), [["`a_b`", "warn", "no grant for `x | y`. Fix: `ergon allow`"]])

    def test_a_link_copied_from_a_docs_page_still_leads_to_the_same_place(self):
        copied = "see [a](../Connect/x.json), [b](#clients), [c](mcp.md#x) and [d](https://example.com)"
        self.assertEqual(
            guides.relink(copied, "local-catalog.md"),
            "see [a](../../Connect/x.json), [b](../local-catalog.md#clients), [c](../mcp.md#x) and [d](https://example.com)")
