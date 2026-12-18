#!/bin/sh
# Writes the per-client setup pages (docs/setup) and docs/troubleshooting.md from their sources:
# the tables in docs/connect.md and docs/local-catalog.md, and a dry run of `ergon connect` for
# each client in a scratch HOME. No client config of yours is read or changed.
#
#   scripts/render-guides.sh           writes the pages
#   scripts/render-guides.sh --check   writes nothing; fails if a page is stale
#
# ERGON_BIN=/path/to/ergon to use a built CLI.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
python3 Site/guides.py record "$@"
python3 Site/guides.py write "$@"
