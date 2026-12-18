# Two Swift apps, one Codex client

Run on 2026-12-18 with Codex CLI 0.172.0, Xcode 27.3 and macOS 27.2.1, on the integration branch at `82ff3c3`. Both apps were rebuilt on that core. All data is synthetic.

| | App 1: CotEditor 7.2.1 | App 2: Maccy 2.8.0+5 |
| --- | --- | --- |
| Developer path | Existing Swift functions | Existing App Intent (`Get`) |
| What runs | Three upstream EditorCore targets compiled into a separate host | All 119 Swift files of Maccy's app target, compiled into the Maccy executable |
| Connection | **Compiled component**, separate process, no running app | **Compiled component**, the app binary in `mcp` mode, no GUI, no running app |
| Live connection to a running app | No | No |
| Tool | `countWords`, `inspectLineEndings` | `getClipboardItem(number)` |
| Typed result in `structuredContent.value` | `"Words: 4"` (string) | `{"text":"İkinci uygulama: Maccy"}` (object, 4 optional string fields) |
| Deployment target | macOS 26 | macOS 14, Maccy's own floor |

Neither result came from a live connection. Both are the apps' original code, compiled from source and launched by Codex as stdio servers.

## Did the client code change?

No. The same `codex app-server` binary and the same requests served both apps. Only the server list changed.

## What changed in client settings

Adding the second app to a Codex `config.toml` that already has the first:

```diff
 [mcp_servers.coteditor]
 command = "/absolute/path/to/.CotEditorTools"
+
+[mcp_servers.maccy]
+command = "/absolute/path/to/Maccy"
+args = ["mcp"]
```

The checks never touch `~/.codex`. They pass the same keys with `-c` and use a temporary `CODEX_HOME`. Test runs add `enable-testing` to `args`.

## How much code the Maccy developer wrote

Counted without blank lines or comments.

| File | Lines | Kind |
| --- | --- | --- |
| [entry.patch](entry.patch) | 1 removed (`@main`) | Change to Maccy |
| [App/Entry.swift](App/Entry.swift) | 11 | App code |
| [App/ClipboardActions.swift](App/ClipboardActions.swift) | 37: binding and registration 18, policy 9, output type 10 | App code |
| [Fixture/SyntheticHistory.swift](Fixture/SyntheticHistory.swift), plus 7 lines in Entry.swift | 24 | Test fixture, debug builds with `enable-testing` only |

That is 48 lines of app code. The only Maccy source file that changes is `MaccyApp.swift`, which loses one line. The intent is untouched. The first version of this example needed 52 lines plus a 32-line entry shim. With core's `serveIfRequested`, `map:` and `ActionOutputObject`, both the shim and the 20-line entity conformance are gone.

## Call records

- [evidence/maccy-only.jsonl](evidence/maccy-only.jsonl): every frame between the check and Codex, Maccy alone.
- [evidence/coteditor-and-maccy.jsonl](evidence/coteditor-and-maccy.jsonl): both servers in one Codex session.

```text
verify --client codex --repeat 10  ->  {"tool":"getClipboardItem","verified":true,...}
getClipboardItem(1) -> {"value": {"text": "İkinci uygulama: Maccy"}}
getClipboardItem(2) -> {"value": {"text": "Ergon synthetic item two"}}
getClipboardItem(3) -> {"value": {"text": "Ergon synthetic item one"}}
getClipboardItem({"number": 4}) -> rejected by app policy (would trap inside Get)
getClipboardItem({"number": 0}) -> rejected by app policy
getClipboardItem({"number": "1"}) -> rejected by schema
getClipboardItem({}) -> rejected by schema
coteditor countWords -> Words: 4 (same Codex session)
```

| Run | startupMs | discoveryMs | firstCallMs | warm calls |
| --- | --- | --- | --- | --- |
| `verify`, Maccy | 866 | 1 | 32 | median 0.6 ms, p95 0.9 ms (10 calls) |
| check_codex.py, Maccy alone | 1515 | 10 | 52 | 2, 1 ms |
| check_codex.py, CotEditor and Maccy | 1106 | 1 | 36 | 1, 1 ms |

Startup covers Codex start and every configured server. These numbers exclude build time and model selection. Maccy's first build takes about 2.5 minutes, mostly dependencies. Later builds take seconds.

## Findings for core

1. `serveIfRequested` accepts only `mcp` and `mcp --check`. Apps with their own launch flags, such as Maccy's `enable-testing`, must strip them and pass `arguments:`.
2. Receipts go to `~/Library/Application Support/<name>/Ergon` in plaintext and ignore `$HOME`. For a clipboard app that means copied text lands on disk. Tests cannot redirect them, so this example renames the app in test mode and deletes the folder afterwards. A receipts location or redaction option would help.
3. `actions:` is a non-throwing autoclosure, so the app turns a registration error into an empty list. The server then fails with "Invalid MCP selection", which is correct but vague.
4. History must load asynchronously before the first read. The policy closure does this lazily, because `serveIfRequested` has no async setup hook.

Not tested: `ergon add` against this intent, Claude Desktop, a live connection to a running Maccy, and Maccy's write intents (`Delete`, `Clear`, `Select`).
