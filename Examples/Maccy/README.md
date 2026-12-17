# Expose an existing App Intent: Maccy

This example takes [Maccy](https://github.com/p0deje/Maccy) 2.8.0+5 ([4f63376](https://github.com/p0deje/Maccy/tree/4f63376667ef8f104f3e211d615551b1983df0ef), MIT), a clipboard manager that already ships App Intents. It exposes the unmodified `Get` intent to Codex as one read tool, `getClipboardItem(number)`. Nothing in Codex changes. The app gets an `mcp` subcommand.

## Shortest setup (App Intent path)

1. Pick an intent that returns a value and runs in the background. Maccy's `Get` returns `HistoryItemAppEntity`.
2. Bind it and decide who may read what ([ClipboardActions.swift](App/ClipboardActions.swift)):

   ```swift
   try AppIntentAdapter.read(
       Get.self, name: "getClipboardItem", description: "...", argument: "number",
       authorize: { number in /* app policy: 1...count, text items only */ },
       bind: { intent, number in intent.selected = false; intent.number = number })
   ```

3. Add an entry point that serves MCP when launched as `Maccy mcp` and starts the app otherwise ([Entry.swift](App/Entry.swift)). Remove `@main` from the `App` struct ([entry.patch](entry.patch)).
4. Add the server to the client. For Codex, in `~/.codex/config.toml`:

   ```toml
   [mcp_servers.maccy]
   command = "/absolute/path/to/Maccy"
   args = ["mcp"]
   ```

## Run the check

Use Xcode 27 on macOS 26 or later, Codex CLI 0.172.0 and Python 3.9+. Fetch the pinned revision into a scratch directory, never your daily Maccy.

```sh
git clone https://github.com/p0deje/Maccy.git /tmp/maccy-src
Examples/Maccy/build.sh /tmp/maccy-src
python3 Examples/Maccy/check_codex.py
```

[build.sh](build.sh) extracts exactly the Swift files Maccy's Xcode target compiles, applies the one-line patch, adds the two app files and builds with Maccy's own dependency versions. The check starts Codex's app-server with a temporary home and no model, connects to `Maccy mcp enable-testing`, calls the tool and writes a JSON Lines transcript. Add `--coteditor ../CotEditor/.build/Scripts/.CotEditorTools` to run both apps in one Codex session.

## Safety

- `enable-testing` is Maccy's own test flag: history lives in memory and preferences in a separate suite. [SyntheticHistory.swift](Fixture/SyntheticHistory.swift) adds three fixed text items only under that flag in debug builds. It is test input, not app code.
- `mcp` mode never runs the app delegate, so Maccy does not watch or write the pasteboard.
- The build is a bare executable with no bundle identifier. It does not use or create `~/Library/Application Support/Maccy` in test mode. Without `enable-testing` it would read the real history store.
- `Get` writes image items to `~/Documents/image.png`, so the example's policy serves text items only.
- `Get` guards with `items.count >= index`, so `number == count + 1` traps inside the intent. The policy bounds `number` to `1...count` before the intent runs.

See [results.md](results.md) for what changed on each side and the call records.
