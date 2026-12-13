#!/bin/bash
# Run after building the four pinned Swift hosts. Emit one JSON object per case.
set -euo pipefail
cd "$(dirname "$0")/../.."
swift_dir="$PWD/../Examples/Trials/Swift"
for app in CotEditor IINA Maccy Rectangle; do
  echo "Checking $app" >&2
  node --experimental-strip-types src/cli.ts verify --client codex --repeat 10 \
    --case "$swift_dir/cases/$app.json" -- "$swift_dir/.build/debug/$app"
done
for app in jq git rg pandoc sqlite brotli; do
  echo "Checking $app" >&2
  node --experimental-strip-types src/cli.ts verify --client codex --repeat 10 \
    --case "examples/trials/cases/$app.json" -- \
    "$(command -v node)" --experimental-strip-types "$PWD/examples/trials/host.ts" "$app"
done
