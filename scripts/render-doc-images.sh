#!/bin/sh
# Draws the pictures the docs use, from the code as it is now, so they never go stale.
# Nothing appears on screen: every view is drawn into a bitmap by a test or by Sheaf's self-test.
#
#   scripts/render-doc-images.sh           writes docs/images/*.png
#   scripts/render-doc-images.sh --check   draws into a scratch folder and fails if a picture is missing
#
# ERGON_BIN=/path/to/ergon to use a built CLI for the Sheaf build.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ergon-doc-images.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# An Ergon app registers itself in the catalog when it starts. Keep that out of the real folders.
export ERGON_CATALOG_DIR="$SCRATCH/catalog" ERGON_RECEIPTS_DIR="$SCRATCH/receipts" ERGON_CATALOG_REGISTER=0

OUT="$ROOT/docs/images"
[ "${1:-}" = "--check" ] && OUT="$SCRATCH/images"
mkdir -p "$OUT"
export ERGON_DOC_IMAGES="$OUT"

# The pane, the pane with one AI app's history open, the first-run explainer, the approval prompt.
swift test --filter "thePaneDrawsOffScreenWithEveryKindOfRow|itDrawsOffScreen|thePromptShowsWhoAsksWhatChangesAndTwoButtons|belowMacOS14ThePaneSaysWhatIsMissingAndWhatStillHolds" >"$SCRATCH/test.log" 2>&1 \
    || { tail -40 "$SCRATCH/test.log"; exit 1; }

# The Sheaf window, drawn by the app's own self-test.
ERGON="${ERGON_BIN:-ergon}"
(cd Examples/Sheaf && "$ERGON" build >"$SCRATCH/sheaf.log" 2>&1 && "$(swift build --show-bin-path)/Sheaf" --self-test >>"$SCRATCH/sheaf.log" 2>&1) \
    || { tail -40 "$SCRATCH/sheaf.log"; exit 1; }

for name in access-pane access-history access-macos13 first-run approval-changes sheaf; do
    [ -s "$OUT/$name.png" ] || { echo "render-doc-images: $name.png was not drawn" >&2; exit 1; }
    echo "$name.png"
done
