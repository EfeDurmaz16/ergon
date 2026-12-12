#!/bin/bash
set -euo pipefail
actions=$(cd "${1:?Pass a local Actions repository}" && pwd)
cd "$(dirname "$0")/../.."
probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
revision=8e46b68fce79988bb078a48b68f3660043010596

# Read only the two reviewed blobs, independent of the working tree.
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
for intent in Boolean GenerateUUID; do
    git -C "$actions" cat-file blob "$revision:Intents Extension/Actions/$intent.swift" > "$probe/$intent.swift"
done
(cd "$probe" && shasum -a 256 -c - <<'HASHES'
67bcb034a010ad3cf108329de2c67b603ea4bec9dc52b0494ffc8f00c36df406  Boolean.swift
2a8074a7ab27860c911f01275098468bb67cba4b22a45752ab734ab48362c8e3  GenerateUUID.swift
HASHES
)

ln -s "$PWD" "$probe/Ergon"
mkdir -p "$probe/Sources/Check"
cp Examples/ExistingIntent/Check.swift "$probe/Boolean.swift" "$probe/GenerateUUID.swift" "$probe/Sources/Check/"
cat > "$probe/Package.swift" <<'SWIFT'
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ActionsCheck", platforms: [.macOS("26.0")],
    dependencies: [.package(path: "Ergon")],
    targets: [.executableTarget(name: "Check", dependencies: [.product(name: "Ergon", package: "Ergon")])]
)
SWIFT
swift run --package-path "$probe" Check "$probe/reads.jsonl"
