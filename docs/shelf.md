# Start with ordinary Swift functions

[Shelf.swift](../Sources/ErgonShelf/Shelf.swift) is a small macOS command-line app with two sample books. It starts with a search function and a bookmark method. Neither requires an App Intent. The host registers both in `Shelf.toolsets()` using typed closures, then decides which ones each caller can access.

## Verify a read and a write

From the package root on macOS 26 or later, run the scripted check.

```sh
swift run ErgonShelf --demo
```

It searches for `Swift`, denies the first bookmark request and approves a new request for the same title. It verifies the in-memory shelf before and after each decision. The scripted choices only exercise synthetic state. A real app must show the resolved action and wait for the user to decide.

## Ask the local model

```sh
swift run ErgonShelf --ask
```

The on-device model receives only `searchBooks`. This check requires a successful read receipt containing `Swift by Example`. It fails if the model is unavailable or skips the search.

## Connect an MCP client

```sh
swift build --product ErgonShelf
echo "$(swift build --show-bin-path)/ErgonShelf"
```

Use the printed path as a stdio command with no arguments. Only `searchBooks` is published. Send `{"query":"Swift"}` and expect `Swift by Example`. The [MCP guide](mcp.md) explains the handshake. Use synthetic inputs. Temporary receipts may contain plaintext inputs and outputs. The app attempts to remove its log directory on normal exit.

Run `python3 Examples/CotEditor/check_codex.py --shelf` after the debug build to verify both the text and structured response in a temporary Codex app-server session. The [check](../Examples/CotEditor/check_codex.py) requires the Codex CLI and Python 3.9+. It runs direct tool calls without a model turn.

## Add a shortcut later

```sh
folder="$(mktemp -d)"
swift run ErgonShelf --generate > "$folder/ErgonShelfIntents.swift"
echo "$folder/ErgonShelfIntents.swift"
```

Review the emitted `ErgonSearchBooksIntent`. Include the generated Swift file and `Shelf.swift` in an iOS app target that links Ergon. For a Mac app target also define the Swift compilation condition `SHELF_LIBRARY` to omit the CLI entry point. The included `ErgonIntentHost` checks that search is still a read at invocation time. Keep that check and add any required access checks when replacing the sample books with real data.
