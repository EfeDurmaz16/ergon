#!/bin/sh
# Writes the API reference (docs/api/*.md) from the compiler's symbol graph of the package.
# Builds the package; shows nothing and starts no app.
#
#   scripts/render-api-docs.sh           writes docs/api/*.md
#   scripts/render-api-docs.sh --check   writes nothing; fails if a page is stale or a public
#                                        symbol has no doc comment (see docs/api/undocumented.txt)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ergon-api-docs.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

# SwiftPM prints where it wrote the graphs; the folder differs between its two build systems.
swift package dump-symbol-graph --minimum-access-level public --skip-synthesized-members >"$SCRATCH/dump.log" 2>&1 \
    || { tail -30 "$SCRATCH/dump.log"; exit 1; }
SYMBOLS="$(sed -n 's/^Files written to //p' "$SCRATCH/dump.log" | tail -1)"
[ -d "$SYMBOLS" ] || { tail -30 "$SCRATCH/dump.log"; echo "render-api-docs: no symbol graph folder in the output above" >&2; exit 1; }

python3 Site/api.py --symbols "$SYMBOLS" "$@"
