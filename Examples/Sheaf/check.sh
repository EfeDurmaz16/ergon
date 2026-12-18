#!/bin/sh
# Checks that the showcase still matches its sources and that its writes behave. Shows nothing
# on screen and changes no file of yours.
# Usage: Examples/Sheaf/check.sh   (ERGON_BIN=/path/to/ergon to use a built CLI)
set -eu
cd "$(dirname "$0")"
ERGON="${ERGON_BIN:-ergon}"

# Nothing here may touch your real catalog or receipts: an Ergon app registers itself in the
# catalog when it starts, and every call writes a receipt. Both go to a folder that is removed.
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ergon-sheaf-check.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
export ERGON_CATALOG_DIR="$SCRATCH/catalog" ERGON_RECEIPTS_DIR="$SCRATCH/receipts" ERGON_CATALOG_REGISTER=0

# The checked-in generated files are what the marks and ergon.json produce today.
# Each output is printed first, so a failure says what differs.
expect() {
    wanted="$1"
    shift
    OUT="$("$@" 2>&1)" || true
    echo "$OUT"
    echo "$OUT" | grep -q "$wanted" || { echo "check.sh: expected \"$wanted\" from: $*" >&2; exit 1; }
}
expect "No changes" "$ERGON" generate --dry-run
expect "5 marked actions are already added as marked" "$ERGON" add --marked --dry-run

"$ERGON" build
# Ask where the build went: SwiftPM's two build systems use different folders.
BIN="$(swift build --show-bin-path)/Sheaf"

# Two reads and three writes, and no warning about a missing hook.
CHECK="$("$BIN" mcp --check 2>&1)"
echo "$CHECK"
[ "$(echo "$CHECK" | grep -c "	read$")" -eq 2 ]
[ "$(echo "$CHECK" | grep -c "	write$")" -eq 3 ]
[ "$(echo "$CHECK" | wc -l | tr -d ' ')" -eq 5 ]

# Every write is listed with its rules and refused while the app is closed.
"$ERGON" verify --writes

# Every tool against a document window that is never on screen: the prompt shows the lines that
# change, Deny writes nothing, and a selection or text that changed while asking writes nothing.
"$BIN" --self-test
echo "Sheaf showcase: ok"
