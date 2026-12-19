# Ergon documentation site

A static site built from the Markdown in `docs/`, plus a landing page and a CLI reference written for the site. One Python 3 script, standard library only, no network, no JavaScript.

**The site is not published anywhere.** Nothing in this repository deploys it, and the CI job only builds and checks it. Publishing it (GitHub Pages or any other host) needs Efe's approval first.

## Build and check

From the repository root:

```sh
python3 Site/build.py                      # writes Site/_site (git-ignored)
python3 -m unittest discover Site/tests    # tests of the renderer, link rewriting and checks
python3 Site/check_links.py                # exits 1 on any problem
open Site/_site/index.html                 # read it in a browser
```

`build.py --out DIR` writes elsewhere. It replaces only a folder it wrote itself.

`.github/workflows/site.yml` runs the same three commands on every pull request and on pushes to `main`.

## Add a page

Add one line to `pages` in `Site/site.json`:

```json
{"source": "docs/release.md", "output": "release.html", "nav": "Releases", "group": "For Mac app developers"}
```

- `source` is the Markdown file, relative to the repository root.
- `output` is the HTML file in the site. Pages are flat, next to `index.html`.
- `nav` is the link text. `group` is the heading the link sits under; pages of one group must be next to each other.
- The order of `pages` is the order of the navigation and of the previous and next links.

The page title is the file's first `#` heading.

## One command for everything generated

`scripts/regenerate-all.sh` runs every generator in the repository: the example apps' generated Swift, the API reference, the setup and troubleshooting pages, the terminal demo, then the site build, link check and tests. `scripts/regenerate-all.sh --check` writes nothing and names each part that is stale. Run it after merging, and after a change to a public symbol, a doctor state or the output of `ergon init`. The docs pictures carry the time of day, so they are written again only with `--pictures`.

## Pages made from other sources

`scripts/render-guides.sh` writes `docs/setup/<client>.md` and `docs/troubleshooting.md`. A setup page takes the client's config file from the table in `docs/connect.md`, the name the client sends from `docs/local-catalog.md`, the "what to do next" line from `Client.swift`, and the entry itself from a dry run of `ergon connect` in a scratch `HOME`. The troubleshooting page has one section for each state `ergon doctor` can name, from the tables in `docs/connect.md`; the write step fails when a state id in the doctor sources has no row. The site tests fail when a committed page is not what its sources give.

## Terminal demo

`scripts/render-terminal-demo.sh` runs `ergon init --example` in an empty scratch folder with its own `HOME`, catalog and receipts, writes what it printed to `docs/demo/init.txt` (build progress, timings and local paths taken out), and draws `docs/images/init-demo.svg` from that text. `--check` fails when a new run prints something else. The site tests check that the picture is drawn from the committed text.

## API reference

`docs/api/*.md` are written by `scripts/render-api-docs.sh` from the compiler's symbol graph of the package, one page for each library an app or a client links. `--check` fails when a page is stale or a public symbol has no doc comment. `docs/api/undocumented.txt` lists the symbols that had none when the check was added; it may only get shorter. The site build itself needs no Swift: it reads the committed pages.

## Search

The build writes `search-index.js` next to the pages: one entry for each heading, with the text under it, code included. `search.js` loads it the first time the box is used and lists the entries that contain every word typed, headings first. It is a script and not JSON to fetch, so search also works when the site is opened from a folder. Nothing is sent anywhere.

## How links are handled

The build rewrites every relative link it finds in a page:

| The link points to | It becomes |
| --- | --- |
| A Markdown file that is a page of the site | That page's `.html`, with the same `#anchor` |
| A file in an asset folder (`assets` in `site.json`, today `docs/images`) | The copied file in the site |
| Any other file or folder of the repository | The repository on GitHub: `repo.url` at `repo.ref` in `site.json`, `blob` for a file, `tree` for a folder |
| Nothing that exists | Left as written, with a warning. The link check then fails on it |

External `http` and `https` links are kept as written and are not fetched.

`repo.ref` is `main`. Files that exist only on a branch that is not merged yet are checked against this checkout, so the check passes, but the links work on GitHub only once the branch is on `main`.

## What the link check fails on

`Site/check_links.py` reads the built HTML and fails when:

- a link or image inside the site names a file the build did not write,
- a `#anchor` is not an `id` on the target page (heading ids follow GitHub's rules, so anchors written for GitHub work),
- a link into the repository names a path that does not exist in this checkout,
- an image is not a file of the site,
- the CLI reference (`Site/pages/cli.md`) has no `usage` block for a command in the usage text of `Tools/Sources/ergon/Commands/Support.swift`, or has one for a command that is gone. The build fills each block from that text, so a new option needs no edit here. A new command needs a section.

## Files

| File | What it is |
| --- | --- |
| `build.py` | The Markdown renderer (a GFM subset: headings, paragraphs, lists, tables, fenced code, block quotes, rules, links, images, emphasis, inline code) and the build |
| `check_links.py` | The checks above |
| `site.json` | Pages, navigation, asset folders, repository URL, CLI reference sources |
| `layout.html` | The page frame, filled with `string.Template` |
| `style.css` | The one stylesheet. Light and dark follow `prefers-color-scheme` |
| `search.js` | The search box. It reads `search-index.js`, which the build writes: one entry for each heading of each page. No network and no dependency. Without JavaScript the box is not shown |
| `pages/index.html` | The landing page. `<!-- sitemap -->` becomes the list of all pages |
| `pages/cli.md` | The CLI reference |
| `tests/test_build.py` | One test per way the build can break |

The renderer does not support raw HTML in Markdown (it is shown as text), setext headings, indented code blocks, reference-style links or footnotes. The docs do not use them.
