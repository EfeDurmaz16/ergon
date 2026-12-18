#!/bin/sh
# Checks that the showcase still matches its sources. Opens no window and changes no data.
# Usage: Examples/Notebook/check.sh   (ERGON_BIN=/path/to/ergon to use a built CLI)
set -eu
cd "$(dirname "$0")"
ERGON="${ERGON_BIN:-ergon}"
# Keep the app's catalog entry and receipts out of the real Application Support.
scratch="$(mktemp -d /tmp/ergon-notebook-check.XXXXXX)"
trap 'rm -rf "$scratch"' EXIT
export ERGON_CATALOG_DIR="$scratch/catalog" ERGON_RECEIPTS_DIR="$scratch/receipts" ERGON_CATALOG_REGISTER=0

# Nothing here may touch your real catalog or receipts: an Ergon app registers itself in the
# catalog when it starts, and every call writes a receipt. Both go to a folder that is removed.
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ergon-notebook-check.XXXXXX")"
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
BIN=.build/out/Products/Debug/Notebook

# Two reads and three writes, and no warning about a missing hook.
CHECK="$("$BIN" mcp --check 2>&1)"
echo "$CHECK"
[ "$(echo "$CHECK" | grep -c "	read$")" -eq 2 ]
[ "$(echo "$CHECK" | grep -c "	write$")" -eq 3 ]
[ "$(echo "$CHECK" | wc -l | tr -d ' ')" -eq 5 ]

# Every write is listed with its rules and refused while the app is closed.
"$ERGON" verify --writes
echo "Notebook showcase: ok"
