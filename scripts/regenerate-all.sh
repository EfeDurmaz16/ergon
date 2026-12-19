#!/bin/sh
# One command for everything in the repository that is written by a script.
#
#   scripts/regenerate-all.sh           writes every generated file again
#   scripts/regenerate-all.sh --check   writes nothing; fails and names each part that is stale
#   scripts/regenerate-all.sh --pictures  as the first, and also writes the docs pictures again
#
# Parts, in order: the example apps' generated Swift, the API reference (docs/api), the setup and
# troubleshooting pages (docs/setup, docs/troubleshooting.md), the terminal demo (docs/demo,
# docs/images/init-demo.svg), the docs pictures (docs/images/*.png), then the site build with its
# link check and tests.
#
# It builds the ergon CLI once and uses it for every part (ERGON_BIN=/path/to/ergon to skip that).
# Catalog and receipts go to a scratch folder, so nothing is registered on this Mac. The pictures
# carry the time of day, so their bytes change on every run: they are only drawn into a scratch
# folder to prove they still can be, and written again only with --pictures.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CHECK=""
PICTURES=""
case "${1:-}" in
  "") ;;
  --check) CHECK="--check" ;;
  --pictures) PICTURES=1 ;;
  *) echo "usage: scripts/regenerate-all.sh [--check | --pictures]" >&2; exit 2 ;;
esac

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ergon-regenerate.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export ERGON_CATALOG_DIR="$SCRATCH/catalog" ERGON_RECEIPTS_DIR="$SCRATCH/receipts" ERGON_CATALOG_REGISTER=0

if [ -z "${ERGON_BIN:-}" ]; then
  echo "== ergon CLI"
  swift build --package-path Tools >"$SCRATCH/cli.log" 2>&1 || { tail -30 "$SCRATCH/cli.log"; echo "regenerate-all: the ergon CLI does not build." >&2; exit 1; }
  ERGON_BIN="$(swift build --package-path Tools --show-bin-path)/ergon"
fi
export ERGON_BIN

FAILED=""
part() {
  name="$1"; shift
  echo "== $name"
  if "$@" >"$SCRATCH/part.log" 2>&1; then
    tail -1 "$SCRATCH/part.log"
  else
    tail -40 "$SCRATCH/part.log"
    FAILED="$FAILED
  $name"
  fi
}

examples() {
  for app in Examples/*/; do
    [ -f "$app/ergon.json" ] || continue
    if [ -n "$CHECK" ]; then
      # A dry run says "No changes." when the generated Swift is what ergon.json gives.
      out="$("$ERGON_BIN" generate --project "$app" --dry-run 2>&1)" || { echo "$out"; return 1; }
      case "$out" in
        "No changes."*) echo "$app: current" ;;
        *) echo "$app: ergon generate would change it:"; echo "$out"; return 1 ;;
      esac
    else
      "$ERGON_BIN" generate --project "$app" || return 1
    fi
  done
}

part "example apps (ergon generate)" examples
part "API reference (scripts/render-api-docs.sh)" scripts/render-api-docs.sh $CHECK
part "setup and troubleshooting pages (scripts/render-guides.sh)" scripts/render-guides.sh $CHECK
part "terminal demo (scripts/render-terminal-demo.sh)" scripts/render-terminal-demo.sh $CHECK
if [ -n "$PICTURES" ]; then
  part "docs pictures (scripts/render-doc-images.sh)" scripts/render-doc-images.sh
else
  part "docs pictures can be drawn (scripts/render-doc-images.sh --check)" scripts/render-doc-images.sh --check
fi
part "site build" python3 Site/build.py
part "site links" python3 Site/check_links.py
part "site tests" python3 -m unittest discover Site/tests

if [ -n "$FAILED" ]; then
  if [ -n "$CHECK" ]; then
    echo "regenerate-all: stale or failing:$FAILED" >&2
    echo "Run scripts/regenerate-all.sh and commit what changes." >&2
  else
    echo "regenerate-all: failed:$FAILED" >&2
  fi
  exit 1
fi
if [ -n "$CHECK" ]; then echo "regenerate-all: everything is current."; else echo "regenerate-all: done."; fi
