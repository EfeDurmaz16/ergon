#!/bin/bash
# Proves that a signed, sandboxed, hardened app works with Ergon, end to end:
#   - `ergon add` on the Sandboxed fixture, then a Release build signed ad hoc with its entitlements
#   - the live socket path in the container is longer than sun_path, and `mcp` still starts
#   - `mcp` serves a read, and its receipts land in the container, where `ergon log --dir` verifies them
#   - `ergon catalog register` writes the app's entry in an isolated catalog folder
#   - `ergon verify --direct` and `ergon verify --writes` pass on the signed binary
# With --gui it also opens the app hidden, relays a read to it over the live socket, runs
# `ergon verify --live` against it, quits it and checks that --live then stops with app_not_running.
# No write is ever called, so no approval sheet is shown.
#
# Usage: scripts/sandbox-check.sh <path to ergon> [--gui]
set -euo pipefail

ergon=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
gui=${2:-}
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ergon-sandbox-check.XXXXXX")" && pwd -P)
id=dev.ergon.fixture.Sandboxed.ergon-check
container="$HOME/Library/Containers/$id/Data"
app="$work/build/Release/Sandboxed.app"
binary="$app/Contents/MacOS/Sandboxed"
receipts="$container/tmp/ergon-check-$$"
launched=""

# Nothing reaches the real catalog or the real receipt folders.
export ERGON_CATALOG_DIR="$work/catalog"
export ERGON_RECEIPTS_DIR="$work/receipts"
export ERGON_CATALOG_REGISTER=0

cleanup() {
    if [ -n "$launched" ]; then pkill -f "^$binary\$" || true; fi
    rm -rf "$receipts" "$work"
}
trap cleanup EXIT

fail() { echo "sandbox-check: $*" >&2; exit 1; }
step() { echo "== $*"; }

step "ergon add on a copy of the Sandboxed fixture"
cp -R "$repo/Tools/Tests/ErgonAddTests/Fixtures/Xcode/Sandboxed" "$work/Sandboxed"
cd "$work/Sandboxed"
"$ergon" add 'Sandboxed/Reverse.swift#reversed(_:)' --read --ergon-path "$repo" \
    --example '{"text":"abc"}' --expect '"cba"' > "$work/add.txt"
grep -q 'runs in the App Sandbox' "$work/add.txt" || fail "ergon add did not explain the sandbox"
"$ergon" add 'Sandboxed/Notes.swift#NoteBook.addNote(_:)' --write --receiver none > /dev/null
grep -q 'liveSocket: "Sandboxed"' Sandboxed/ErgonEntry.generated.swift || fail "no live socket in the entry"

step "Release build, signed ad hoc with hardened runtime and the sandbox"
xcodebuild -project Sandboxed.xcodeproj -target Sandboxed -configuration Release \
    -clonedSourcePackagesDirPath "$work/SourcePackages" PRODUCT_BUNDLE_IDENTIFIER="$id" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO \
    SYMROOT="$work/build" build > "$work/build.log" 2>&1 || { tail -40 "$work/build.log"; fail "build failed"; }
codesign --verify --deep --strict "$app" || fail "codesign --verify failed"
# Read whole outputs first: with pipefail, grep -q closing a pipe early fails the command.
signature=$(codesign -dvv "$app" 2>&1)
entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null)
[[ "$signature" == *"flags="*"runtime"* ]] || fail "no hardened runtime"
[[ "$entitlements" == *"com.apple.security.app-sandbox</key><true/>"* ]] || fail "the signature does not turn the sandbox on"

socket="$container/tmp/ergon-$(id -u)/Sandboxed.sock"
step "socket path is ${#socket} bytes"
[ "${#socket}" -ge 104 ] || fail "the container path is short here (${#socket} bytes); the check proves nothing"

call() {
    {
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"sandbox-check","version":"0"}}}' \
            '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
            '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reversed","arguments":{"text":"abc"}}}'
        sleep 2
    } | ERGON_RECEIPTS_DIR="$receipts" "$binary" mcp 2> "$work/mcp.err"
}

step "mcp serves a read with the app closed"
call > "$work/mcp.out" || { cat "$work/mcp.err"; fail "mcp exited with an error"; }
grep -q '"text":"cba"' "$work/mcp.out" || { cat "$work/mcp.out" "$work/mcp.err"; fail "no answer to the read"; }
if grep -q 'longer than' "$work/mcp.err"; then cat "$work/mcp.err"; fail "socket path refused"; fi

step "receipts are in the container and their chain verifies"
[ -f "$receipts/receipts.jsonl" ] || fail "no receipts in $receipts"
[[ "$("$ergon" log --dir "$receipts")" == *"chain verified"* ]] || fail "ergon log did not verify the chain"

step "ergon catalog register writes the entry in an isolated catalog"
"$ergon" catalog register "$binary" > "$work/register.txt" || { cat "$work/register.txt"; fail "register failed"; }
entry="$ERGON_CATALOG_DIR/apps/sandboxed.json"
[ -f "$entry" ] || fail "no catalog entry at $entry"
grep -q "\"socket\" : \"$socket\"" "$entry" || { cat "$entry"; fail "the entry does not name the container socket"; }

step "ergon verify on the signed binary"
[[ "$("$ergon" verify --direct --binary "$binary")" == *"1/1 verified"* ]] || fail "ergon verify --direct failed"
[[ "$("$ergon" verify --writes --binary "$binary")" == *"1/1 writes verified"* ]] || fail "ergon verify --writes failed"

if [ "$gui" = "--gui" ]; then
    step "open the app hidden and relay a read over the live socket"
    rm -f "$socket"  # left by an earlier run that was killed
    open -g -j -n --stderr "$work/app.err" --env ERGON_CATALOG_DIR="$receipts/catalog" --env ERGON_RECEIPTS_DIR="$receipts" "$app"
    launched=1
    for _ in $(seq 1 50); do [ -S "$socket" ] && break; sleep 0.2; done
    [ -S "$socket" ] || { cat "$work/app.err" 2>/dev/null; fail "the app did not create $socket"; }
    # The socket file can be there a moment before the app accepts on it.
    for _ in $(seq 1 10); do
        call > "$work/live.out" || true
        grep -q 'Relaying to the running Sandboxed app' "$work/mcp.err" && break
        sleep 0.5
    done
    grep -q 'Relaying to the running Sandboxed app' "$work/mcp.err" || { cat "$work/mcp.err"; fail "mcp did not relay"; }
    grep -q '"text":"cba"' "$work/live.out" || fail "no answer through the app"

    step "ergon verify --live reads from the open app, through its container socket"
    live=$("$ergon" verify --live --direct --binary "$binary") || { echo "$live"; fail "ergon verify --live failed"; }
    [[ "$live" == *"Live: the answers come from the running Sandboxed"* && "$live" == *"1/1 verified"* ]] || { echo "$live"; fail "ergon verify --live did not verify"; }
    pkill -f "^$binary\$" || true
    launched=""
    for _ in $(seq 1 25); do pgrep -f "^$binary\$" > /dev/null || break; sleep 0.2; done
    closed=$("$ergon" verify --live --direct --binary "$binary" 2>&1) && fail "ergon verify --live passed with the app closed"
    [[ "$closed" == *"app_not_running"* ]] || { echo "$closed"; fail "no app_not_running with the app closed"; }
fi

echo "sandbox-check: passed"
