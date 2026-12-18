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

Each bindable row ends with the exact id that `ergon add` needs, already quoted for the shell:

```text
           id         'Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)'
```

`ergon scan . --json` prints every candidate, including the ones that cannot be bound.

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

`ergon verify` needs an example for every read. To see what a read returns, build and call it once:

```sh
ergon call projects --arguments '{}'
```

`call` prints the real result and the exact `ergon add <id> --read --example '{}' --expect '<value>'` line to record it. Check that the value is correct before you paste it. Only `ergon.json` changes, so no rebuild is needed. `call` refuses writes.

## Limits

Some functions trap or misbehave on inputs their types allow, such as an index past the end of a list. Put the bounds next to the binding:

```sh
ergon add '<id>' --read --limit number=1... --limit 'unit=hours|minutes'
```

The input's type says what a range means:

| Input | `--limit` | Means |
| --- | --- | --- |
| `Int`, `Double` | `number=1...10`, `number=1...`, `number=...10` | the value |
| `String` | `title=1...80` | the length in characters |
| `String`, String enum | `unit='hours\|minutes'` | the allowed values |
| array | `tags=...10` | the most items |

`number=none` removes a limit. Limits are stored in `ergon.json`, shown to the client in the tool's `inputSchema`, and checked before your code runs. The server checks with the same schema the client sees, so the two cannot disagree. A call outside a limit gets a tool error that names it, such as `number must be at least 1.`

A bound that depends on the app's data, such as "at most the number of items in the history", needs code. Add `--check`, and the generated file declares a protocol with your tool's typed arguments. Conform to it in your own file:

```swift
extension ErgonActions: ErgonCheckGet {
    static func checkGet(selected: Bool?, number: Int?) throws {
        let count = AppState.shared.history.items.count
        if let number, number > count {
            throw InputRejected("number must be at most \(count), the number of items in the history.")
        }
    }
}
```

The check runs before the action. For a write it runs before the approval sheet and again after approval. The `InputRejected` text becomes the tool error and nothing else of the tool runs. Any other error is reported without its text. Without the conformance, no check runs.

## Writes

`ergon add <id> --write` exposes a write. The user approves each call in your app:

- `<App> mcp` relays the client to the running app over a local socket.
- The app shows a sheet on its front window with the tool name and arguments. Deny is the default button and Escape denies.
- A denied write does not run and leaves a `denied` receipt. An approved write runs once; the same call again is refused as a duplicate.
- When the app is closed, `<App> mcp` serves your reads itself and lists no writes. Open the app to use them.

`ergon add` generates all of this for an AppKit or SwiftUI app: the entry starts the relay, and the app serves its tools once it has launched. You write no Swift. For a friendlier sheet, add `--preview` and conform to the generated `ErgonPreview<Tool>` protocol in your own file. Keep it pure: it runs before the user decides.

`ergon verify` and `ergon call` check reads only, and they never reach your running app: they set `ERGON_LOCAL=1`, which makes `<App> mcp` serve reads from its own process. Nothing approves a write for you.

### Approve writes in a hand-written entry

Without `ergon add`, wire the same thing yourself:

```swift
// In the app, once it has launched. Keep the returned value.
live = try MCPServer.serveOverSocket(
    name: "MyApp", actions: actions, reads: ["selectionInfo"], writes: ["deleteLines"],
    confirmWrite: { await WriteAlert.confirm($0, attachedTo: documentWindow) })

// In the entry point, before AppKit starts.
MCPServer.serveIfRequested(
    name: "MyApp", actions: actions, reads: ["selectionInfo"], writes: ["deleteLines"],
    liveSocket: "MyApp", whenAppIsClosed: .readsOnly)
```

The app listens on `ergon-<uid>/MyApp.sock` in its temporary folder (`NSTemporaryDirectory()`) and serves only peers with the same user id. `mcp` copies bytes both ways and decides nothing. If the client disconnects while the sheet is open, the write is denied and receipted. `.readsOnly` serves reads from the `mcp` process when the app is closed; `.refuse` lists every tool and fails each call with a message to open the app. stderr says which. One client is served at a time. [Examples/CotEditor/Live](../Examples/CotEditor/Live) wires this into CotEditor.

## Connect a client

`ergon add` prints the entries for Codex (`~/.codex/config.toml`) and Claude Desktop (`claude_desktop_config.json`). They point at `.build/debug/<App> mcp`. `ergon verify` does not need them. Add them only when you want that client to use the app.

### One entry for every app

Instead of one client entry per app, configure the client once with the local catalog:

```toml
[mcp_servers.ergon-catalog]
command = "/absolute/path/to/ergon"
args = ["catalog", "mcp"]
startup_timeout_sec = 30
```

Then add apps without touching the client again:

```sh
ergon catalog register .build/debug/Pantry   # or launch the app once: it registers itself
ergon catalog list                            # registered apps, their tools, and what is allowed
ergon catalog allow pantry                    # reads only; add --writes, or --only <tool>
ergon catalog deny pantry
```

A newly registered app is not allowed. `ergon catalog mcp` lists each allowed tool as `<app>__<tool>`, such as `pantry__expiringSoon`, starts the app's own `mcp` on first use and passes each call through unchanged. Limits, checks and the in-app approval for writes still run in the app. Moving or replacing the app binary, or adding a tool, needs another `allow`. Codex 0.172 picks up a newly allowed app in a new session. See [the decision](decisions/2026-12-18-local-catalog.md).

## When the source changes

`ergon generate` rebuilds the bindings from `ergon.json`. If a selected function was renamed or its signature changed, `generate` names it and stops. Run `ergon remove <tool>` and `ergon add` it again with its new id. The previously generated binding can still build and pass `verify` until you regenerate, so run `ergon generate` after editing a selected function.
