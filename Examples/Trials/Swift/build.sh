#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
while read -r app repo commit file hash; do
    target=".build/Trials/$app"
    mkdir -p "$target"
    if [[ ! -f "$target/Upstream.swift" ]]; then
        gh api "repos/$repo/contents/$file?ref=$commit" -H 'Accept: application/vnd.github.raw+json' > "$target/Download"
        echo "$hash  $target/Download" | shasum -a 256 -c -
        mv "$target/Download" "$target/Upstream.swift"
    fi
    echo "$hash  $target/Upstream.swift" | shasum -a 256 -c -
    cp Host.swift "$target/Host.swift"
done < sources.txt
swift build -j 2
