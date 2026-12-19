#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."

client="${ERGON_CLIENT_TOKEN:?Set the demo client token}"
unset ERGON_CLIENT_TOKEN ERGON_PROVIDER_TOKEN ERGON_READER_TOKEN
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
export CLANG_MODULE_CACHE_PATH="$probe/modules"
flags=(-swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx26.0")
swiftc "${flags[@]}" -module-name ErgonCore -package-name Ergon -emit-library -static -emit-module \
    -emit-module-path "$probe/ErgonCore.swiftmodule" Sources/ErgonCore/*.swift -o "$probe/libErgonCore.a"
swiftc "${flags[@]}" -module-name Ergon -package-name Ergon -emit-library -static -emit-module -I "$probe" \
    -emit-module-path "$probe/Ergon.swiftmodule" Sources/Ergon/*.swift -o "$probe/libErgon.a"
swiftc "${flags[@]}" -I "$probe" -L "$probe" -lErgon -lErgonCore \
    Connect/examples/assistant/Assistant.swift -o "$probe/Assistant"
ERGON_CLIENT_TOKEN="$client" "$probe/Assistant"
