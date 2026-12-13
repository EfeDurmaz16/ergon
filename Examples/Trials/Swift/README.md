# Four Swift app components through Ergon

Each host compiles one unmodified Swift file from a different macOS project. The [adapter](Host.swift) registers one read and exposes it over stdio. Requests use synthetic text. The trials do not launch the apps, access the clipboard, inspect windows, start playback or require an Apple model. These are component checks, with no claim of adoption by the upstream projects.

| Source at the tested revision | Export | Expected result |
| --- | --- | --- |
| [CotEditor URL encoding](https://github.com/coteditor/CotEditor/blob/02c5e06c431f2caeb10d6e0b951a31b5fe811fb3/Packages/EditorCore/Sources/String%2BURLEncode.swift) | `encodeComponent` | `foo%20bar%20%2B%20baz` |
| [IINA aspect ratio syntax](https://github.com/iina/iina/blob/663e82014ba0677b7a35654e8d67d06f534e1869/iina/Regex.swift) | `matchesAspect` | `true` for `16:9` |
| [Maccy string shortening](https://github.com/p0deje/Maccy/blob/4f63376667ef8f104f3e211d615551b1983df0ef/Maccy/Extensions/String%2BShortened.swift) | `shortenTitle` | `Ergon` |
| [Rectangle ordered deduplication](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/Utilities/SequenceExtension.swift) | `uniqueTitles` | `Notes,Mail,Music` |

## Repeat locally

Use macOS 26, Swift 6.4, GitHub CLI with public repository access, Codex CLI and the local Ergon Connect CLI on PATH. From this directory, review [sources.txt](sources.txt) before running the following commands. Each row contains an application name, repository, commit, file path and SHA-256 digest.

```sh
./build.sh
for app in CotEditor IINA Maccy Rectangle; do
  ergon-connect verify --client codex --case "$PWD/cases/$app.json" -- "$PWD/.build/debug/$app" || exit 1
done
```

The first build fetches only the four selected files into `.build/Trials` using `gh`. Later builds recheck cached bytes and fail on a digest mismatch. IINA uses Swift 5 language mode for its regex helper. Its case tests syntax only. The adapter accepts up to 64 ASCII bytes for this operation.

Use a trusted local checkout and synthetic inputs. Ergon's temporary receipt log may survive an interrupted process. Keep fetched files and compiled binaries local. Review each upstream license before redistribution.
