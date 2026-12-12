#!/bin/bash
set -euo pipefail
source_dir=$(cd "${1:?Pass a local CotEditor checkout}" && pwd)
cd "$(dirname "$0")"
revision=02c5e06c431f2caeb10d6e0b951a31b5fe811fb3
mkdir -p .build/EditorCore
git -C "$source_dir" archive "$revision:Packages/EditorCore/Sources" LineEnding StringUtils ValueRange \
    | tar -xf - -C .build/EditorCore
swift build --product CotEditorTools
mkdir -p .build/Scripts
cp "$(swift build --show-bin-path)/CotEditorTools" .build/Scripts/.CotEditorTools
cp 'Selection Report.sh' .build/Scripts/
if [[ ${2:-} == --check-selection ]]; then
    git -C "$source_dir" show "$revision:CotEditor/Sources/Utilities/UserUnixTask.swift" > .build/UserUnixTask.swift
    swiftc -swift-version 6 -target "$(uname -m)-apple-macosx26.0" \
        .build/UserUnixTask.swift SelectionCheck.swift -o .build/SelectionCheck
    .build/SelectionCheck "$PWD/.build/Scripts/Selection Report.sh"
fi
