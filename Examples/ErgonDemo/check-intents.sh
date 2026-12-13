#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.."
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
export CLANG_MODULE_CACHE_PATH="$probe/modules"

swift build --scratch-path "$probe/build" --manifest-cache local
bin="$(swift build --scratch-path "$probe/build" --show-bin-path)"
cp -R "$bin/Ergon_ErgonTools.bundle" "$probe/"
cat > "$probe/IntentCheck.swift" <<'SWIFT'
import AppIntents
import Foundation

@main
struct IntentCheck {
    @MainActor
    static func main() async throws {
        let list = ListErgonActionsIntent()
        list.domain = "text"
        let textActions = try await list.perform()
        precondition(textActions.value == ["text.countWords"])

        let count = CountWordsIntent()
        for (input, expected) in [
            ("", 0), (" \t\n ", 0), ("Yarın\u{A0}yağmur\nvar.", 3), ("re-use", 1), ("👩‍💻 Türkçe", 2),
            (String(repeating: "ş", count: 32_768), 1)
        ] {
            count.text = input
            let result = try await count.perform()
            precondition(result.value == expected)
        }
        count.text = String(repeating: "ş", count: 32_769)
        do {
            _ = try await count.perform()
            fatalError("Oversized text reached the tool")
        } catch is AppIntentError {}
        print("Discovery, word counts and UTF-8 size limits passed.")
    }
}
SWIFT
swiftc -swift-version 6 -target "$(uname -m)-apple-macosx26.0" \
    -I "$bin" -L "$bin" -lErgonTools -lErgon \
    Examples/ErgonDemo/ErgonDemo/CapabilityIntents.swift "$probe/IntentCheck.swift" \
    -o "$probe/Check"
"$probe/Check"
