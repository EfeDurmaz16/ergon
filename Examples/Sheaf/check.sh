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
    echo "$OUT" | grep -q "$wanted" || fail "expected \"$wanted\" from: $*"
}
fail() {
    echo "check.sh: $*" >&2
    exit 1
}
# How many lines of the tool list match, against how many there must be.
count() {
    found="$(echo "$CHECK" | grep -c "$1" || true)"
    [ "$found" -eq "$2" ] || fail "expected $2 $3 in the tool list, found $found"
}
expect "No changes" "$ERGON" generate --dry-run
expect "5 marked actions are already added as marked" "$ERGON" add --marked --dry-run

"$ERGON" build || fail "the build failed"
# Ask where the build went: SwiftPM's two build systems use different folders.
BIN="$(swift build --show-bin-path)/Sheaf"

# Two reads and three writes, and no warning about a missing hook.
[ -x "$BIN" ] || fail "the build left no binary at $BIN"
CHECK="$("$BIN" mcp --check 2>&1)" || { echo "$CHECK"; fail "\"$BIN mcp --check\" exited with an error"; }
echo "$CHECK"
count "	read$" 2 "reads"
count "	write$" 3 "writes"
count "" 5 "lines in all (a sixth line is a warning)"

# Every write is listed with its rules and refused while the app is closed.
"$ERGON" verify --writes || fail "\"ergon verify --writes\" failed"

# Every tool against a document window that is never on screen: the prompt shows the lines that
# change, Deny writes nothing, and a selection or text that changed while asking writes nothing.
"$BIN" --self-test || fail "the self-test failed"
echo "Sheaf showcase: ok"
