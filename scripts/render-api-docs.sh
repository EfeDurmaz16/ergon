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
# The dump can fail on a module the reference does not cover (Xcode 26.6 fails on the package's
# test module); that is fine as long as every module the reference documents has its graph.
dumped=0
swift package dump-symbol-graph --minimum-access-level public --skip-synthesized-members >"$SCRATCH/dump.log" 2>&1 || dumped=$?
SYMBOLS="$(sed -n 's/^Files written to //p' "$SCRATCH/dump.log" | tail -1)"
[ -d "$SYMBOLS" ] || { tail -30 "$SCRATCH/dump.log"; echo "render-api-docs: no symbol graph folder in the output above" >&2; exit 1; }
if [ "$dumped" -ne 0 ]; then
    for module in ErgonCore ErgonMCP ErgonAccess ErgonClient; do
        [ -f "$SYMBOLS/$module.symbols.json" ] || { tail -30 "$SCRATCH/dump.log"; echo "render-api-docs: no symbol graph for $module" >&2; exit 1; }
    done
    grep -iE "error" "$SCRATCH/dump.log" | head -5 >&2
    echo "render-api-docs: the symbol graph dump failed (status $dumped), but every documented module has its graph" >&2
fi

python3 Site/api.py --symbols "$SYMBOLS" "$@"
