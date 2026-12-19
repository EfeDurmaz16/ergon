#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
example=Examples/CapabilityMacro
host="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host"
probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
swift build --target Ergon --scratch-path "$probe/build"
bin=$(swift build --scratch-path "$probe/build" --show-bin-path)
swiftc -swift-version 6 -module-name ReadPlugin -emit-library -I "$host" -L "$host" \
    -Xlinker -rpath -Xlinker "$host" "$example/ReadMacro.swift" -o "$probe/libReadPlugin.dylib"
args=(-swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx26.0" -I "$bin"
      -load-plugin-library "$probe/libReadPlugin.dylib" "$example/Probe.swift")
swiftc "${args[@]}" "$bin/ErgonCore.o" "$bin/Ergon.o" -Xfrontend -dump-macro-expansions -o "$probe/check"
"$probe/check"
if swiftc "${args[@]}" -D REJECT_WRITES -typecheck 2>"$probe/errors"; then
    echo 'The macro accepted an unsupported write.' >&2
    exit 1
fi
grep -q 'a result and explicit .read' "$probe/errors"
echo 'Unsupported write rejected.'
