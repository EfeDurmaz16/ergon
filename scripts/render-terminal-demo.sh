#!/bin/sh
# Records the terminal demo from a real run and draws it as an SVG.
# From an empty folder to a verified call with `ergon init --example`, in a scratch folder with its own HOME,
# catalog and receipts. Opens no window and leaves nothing running.
#
#   scripts/render-terminal-demo.sh           writes docs/demo/init.txt and docs/images/init-demo.svg
#   scripts/render-terminal-demo.sh --check   writes nothing; fails if a new run gives another text
#
# ERGON_BIN=/path/to/ergon to use a built CLI.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
python3 Site/demo.py record "$@"
python3 Site/demo.py draw "$@"
