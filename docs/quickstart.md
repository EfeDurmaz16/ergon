# Expose a Swift function to Codex in five commands

This guide takes a Mac app that has no Ergon code and makes one of its functions callable by Codex over MCP. It needs macOS 26, Xcode 26 and Codex CLI 0.172.0 on `PATH`. Codex does not need an API key for `ergon verify`: it starts an isolated `codex app-server` and calls the tool directly, without a model turn. It does not change your `~/.codex/config.toml`.

## 1. Build the `ergon` command

From your Ergon checkout:

```sh
swift build --package-path Tools --product ergon
export PATH="$(swift build --package-path Tools --show-bin-path):$PATH"
```

The rest of this guide runs from your app's package root.

## 2. Find candidates

```sh
ergon scan .
```

`scan` reads source files only. It lists functions, methods, computed properties and App Intents with their JSON types and the receiver Ergon will call them on, such as `Pantry.shared`. Candidates it cannot bind say why and how to fix it.

The id that `ergon add` needs is the file path, `#`, then the symbol. For a method printed as `Pantry.expiringSoon(withinDays:)` in `Sources/Pantry/Pantry.swift`, the id is:

```text
Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)
```

`ergon scan . --json` prints every id.

## 3. Select a read and give it an example

```sh
ergon add 'Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)' --read \
  --ergon-path /absolute/path/to/ergon \
  --example '{"days":3}' --expect '["spinach","milk"]' --dry-run
```

`--dry-run` prints every change as a diff and writes nothing. Run it again without `--dry-run` to write. `add` creates `ergon.json` and a generated `ErgonActions.generated.swift`, adds the `ErgonMCP` dependency to `Package.swift`, and adds two marked lines to `main.swift`. For an app with `@main`, it adds `ErgonEntry.generated.swift` instead, which starts the server for `<App> mcp` and otherwise launches your app. You write no Swift by hand.

`--expect` is the exact JSON the tool must return, compared by type and value: `2450` and `"2450"` are different. If you do not know the value yet, see [Find the expected value](#find-the-expected-value).

Pass `--ergon-path` only for the first `add`. Later `add` calls reuse it from `ergon.json`.

## 4. Build and check

```sh
swift build
.build/debug/Pantry mcp --check
```

`mcp --check` lists each exposed tool and its effect, such as `expiringSoon	read`. Running the app without `mcp` starts it as before.

## 5. Verify through Codex

```sh
ergon verify
```

```text
Path: Codex app-server (codex-cli 0.172.0)
verified	expiringSoon {"days":3}	expected ["spinach","milk"]	actual ["spinach","milk"]	[codex]
1/1 verified.
```

A mismatch or a wrong type exits nonzero and shows both values. Add `--repeat 10 --json` for startup, first-call and warm timings. `--direct` speaks MCP to the app without Codex, which is useful when Codex is not installed.

## Find the expected value

`ergon verify` needs an example for every tool and stops with `Nothing to verify` otherwise. To see what a read returns, run one direct call with a placeholder:

```sh
ergon verify --direct --tool projects --arguments '{}' --expected 'null'
```

The failure line prints the actual value. Check that it is correct, then record it with `ergon add <id> --read --example '{}' --expect '<value>'`. Only `ergon.json` changes, so no rebuild is needed.

## Writes

`ergon add <id> --write` exposes a write. The app denies it until you pass a `confirmWrite` handler to `MCPServer.serveIfRequested`. `ergon verify` checks reads only. Do not give a write an `--example`, or `verify` reports it as failed.

## Connect a client

`ergon add` prints the entries for Codex (`~/.codex/config.toml`) and Claude Desktop (`claude_desktop_config.json`). They point at `.build/debug/<App> mcp`. `ergon verify` does not need them. Add them only when you want that client to use the app.

## When the source changes

`ergon generate` rebuilds the bindings from `ergon.json`. If a selected function was renamed or its signature changed, `generate` names it and stops. Run `ergon remove <tool>` and `ergon add` it again with its new id. The previously generated binding can still build and pass `verify` until you regenerate, so run `ergon generate` after editing a selected function.
