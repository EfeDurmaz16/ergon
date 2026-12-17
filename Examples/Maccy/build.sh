#!/bin/bash
# Build Maccy from its original sources with the Ergon entry point. Synthetic data only.
set -euo pipefail
source_dir=$(cd "${1:?Pass a local Maccy checkout}" && pwd)
cd "$(dirname "$0")"
revision=4f63376667ef8f104f3e211d615551b1983df0ef
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
rm -rf .build/MaccySources
mkdir -p .build/MaccySources
# Only Swift sources. Assets, localizations and sounds are GUI-only and not needed by `mcp`.
git -C "$source_dir" archive "$revision" Maccy | tar -xf - -C .build/MaccySources --strip-components 1
find .build/MaccySources -type f ! -name '*.swift' -delete
find .build/MaccySources -depth -type d -empty -delete
# Compile exactly what Maccy's Xcode target compiles. GlobalHotKey.swift is in the tree but not the target.
git -C "$source_dir" show "$revision:Maccy.xcodeproj/project.pbxproj" > .build/project.pbxproj
find .build/MaccySources -name '*.swift' | while read -r file; do
    grep -qF "/* $(basename "$file") in Sources */" .build/project.pbxproj || rm "$file"
done
# The app developer's change: one moved @main, two new files.
patch -s -d .build/MaccySources -p1 < entry.patch
cp App/*.swift .build/MaccySources/
# Test-only fixture. Compiled in DEBUG and active only with Maccy's own `enable-testing` flag.
cp Fixture/*.swift .build/MaccySources/
swift build --product Maccy
echo "$(swift build --show-bin-path)/Maccy"
