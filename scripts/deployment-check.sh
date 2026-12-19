#!/bin/bash
# Proves that an app with a given deployment target and Swift language mode can use Ergon:
# `ergon add` (a read and a write), a build with the real ErgonMCP, no warning in the generated
# files, and `ergon verify --direct` and `--writes` on the built binary. The write is never
# approved: with the app closed it is refused, so no approval UI is shown.
#
# Usage: scripts/deployment-check.sh <path to ergon> <package|project> <macOS version> <5|6>
#   package  the SwiftPM fixture (Fixtures/Floor/Package), platforms set to that version
#   project  the Xcode fixture (Fixtures/Floor/Project), MACOSX_DEPLOYMENT_TARGET set
#   5        Swift 5 language mode; 6: Swift 6 with complete concurrency checking
set -euo pipefail

ergon=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
shape=$2
macos=$3
mode=$4
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ergon-deployment-check.XXXXXX")" && pwd -P)
# The build cache goes with the rest of the check, not to ~/Library/Caches/Ergon.
export ERGON_BUILD_CACHE="$work/build-cache"

export ERGON_CATALOG_DIR="$work/catalog"
export ERGON_RECEIPTS_DIR="$work/receipts"
export ERGON_CATALOG_REGISTER=0
trap 'rm -rf "$work"' EXIT

fail() { echo "deployment-check: $*" >&2; exit 1; }
step() { echo "== $*"; }

major=${macos%%.*}
case "$shape" in
package)
    cp -R "$repo/Tools/Tests/ErgonAddTests/Fixtures/Floor/Package" "$work/Floor"
    sed -i '' "s/.macOS(.v14)/.macOS(.v$major)/; s/swiftLanguageModes: \[.v6\]/swiftLanguageModes: [.v$mode]/" "$work/Floor/Package.swift"
    grep -q ".macOS(.v$major)" "$work/Floor/Package.swift" || fail "could not set the platform"
    sources=Sources/Floor
    ;;
project)
    cp -R "$repo/Tools/Tests/ErgonAddTests/Fixtures/Floor/Project" "$work/Floor"
    pbx="$work/Floor/Floor.xcodeproj/project.pbxproj"
    sed -i '' "s/MACOSX_DEPLOYMENT_TARGET = 14.0;/MACOSX_DEPLOYMENT_TARGET = $macos;/" "$pbx"
    if [ "$mode" = 5 ]; then
        sed -i '' 's/SWIFT_VERSION = 6.0;/SWIFT_VERSION = 5.0;/; s/SWIFT_STRICT_CONCURRENCY = complete;/SWIFT_STRICT_CONCURRENCY = minimal;/' "$pbx"
    fi
    grep -q "MACOSX_DEPLOYMENT_TARGET = $macos;" "$pbx" || fail "could not set the deployment target"
    sources=Floor
    ;;
*) fail "shape is package or project" ;;
esac
cd "$work/Floor"

step "$shape, macOS $macos, Swift $mode: ergon add"
"$ergon" add "$sources/Shelf.swift#titled(_:)" --read --ergon-path "$repo" \
    --example '{"text":"the hobbit"}' --expect '"The Hobbit"' > "$work/add.txt" 2>&1 || { cat "$work/add.txt"; fail "ergon add refused the read"; }
"$ergon" add "$sources/Shelf.swift#Shelf.shelve(_:)" --write > "$work/add.txt" 2>&1 || { cat "$work/add.txt"; fail "ergon add refused the write"; }

step "build"
"$ergon" build > "$work/build.log" 2>&1 || { tail -60 "$work/build.log"; fail "build failed"; }
# Warnings in the generated files count as errors: the app's own code is not ours to judge.
if grep -E "ErgonActions\.generated\.swift|ErgonEntry\.generated\.swift" "$work/build.log" | grep -q "warning:"; then
    grep -E "Ergon(Actions|Entry)\.generated\.swift.*warning:" -A3 "$work/build.log" | head -40
    fail "warnings in the generated code"
fi

step "ergon verify --direct and --writes"
direct=$("$ergon" verify --direct 2>&1) || { echo "$direct"; fail "ergon verify --direct failed"; }
[[ "$direct" == *"1/1 verified"* ]] || { echo "$direct"; fail "the read was not verified"; }
writes=$("$ergon" verify --writes 2>&1) || { echo "$writes"; fail "ergon verify --writes failed"; }
[[ "$writes" == *"1/1 writes verified"* ]] || { echo "$writes"; fail "the write was not verified"; }

echo "deployment-check: passed ($shape, macOS $macos, Swift $mode)"
