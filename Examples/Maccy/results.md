# Two Swift apps, one Codex client

Run on 2026-12-18 with Codex CLI 0.172.0, Xcode 27.3, macOS 27.2.1, Ergon at `cacc32f`. All data is synthetic.

| | App 1: CotEditor 7.2.1 | App 2: Maccy 2.8.0+5 |
| --- | --- | --- |
| Developer path | Existing Swift functions | Existing App Intent (`Get`) |
| What runs | Three upstream EditorCore targets compiled into a separate host | All 119 Swift files of Maccy's app target compiled into the Maccy executable |
| Connection | **Compiled component**, separate process, no running app | **Compiled component**, the app binary in `mcp` mode, no running app, no GUI |
| Live connection to a running app | No | No |
| Tools | `countWords`, `inspectLineEndings` | `getClipboardItem(number)` |
| Result type | Scalar string, `structuredContent.value` | Object (5 nullable string fields), text JSON only (see gaps) |
| Codex result | Words: 4 | `{"text":"İkinci uygulama: Maccy","html":null,"richText":null,"file":null,"image":null}` |

Neither result came from a live connection. Both are the apps' original code compiled from source and launched by Codex as stdio servers.

## Did the client code change?

No. The same `codex app-server` binary and the same probe protocol served both apps. Only the server list changed.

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

The checks never touch `~/.codex`. They pass the same keys with `-c`, in a temporary `CODEX_HOME`. The test run also adds `enable-testing` to `args`.

## How much code the Maccy developer wrote

| File | Lines (no blanks or comments) | Kind |
| --- | --- | --- |
| [entry.patch](entry.patch) | 1 removed (`@main`) | App change |
| [App/Entry.swift](App/Entry.swift) | 11 | App code |
| [App/ClipboardActions.swift](App/ClipboardActions.swift) | 41, of which 20 are an `ActionOutput` conformance for the intent's entity | App code |
| [Fixture/SyntheticHistory.swift](Fixture/SyntheticHistory.swift) and 3 lines in Entry.swift | 20 | Test fixture, debug and `enable-testing` only |
| [Shim/ServeIfRequested.swift](Shim/ServeIfRequested.swift) | 32 | Stand-in for the planned `ErgonMCP.serveIfRequested`, not developer code |

No Maccy source file other than `MaccyApp.swift` changed, and that change removes one line. The intent itself is untouched.

## Call records

- [evidence/maccy-only.jsonl](evidence/maccy-only.jsonl): every frame between the check and Codex for Maccy alone.
- [evidence/coteditor-and-maccy.jsonl](evidence/coteditor-and-maccy.jsonl): both servers in one Codex session.

```text
getClipboardItem(1) -> {"text":"İkinci uygulama: Maccy",...}
getClipboardItem(2) -> {"text":"Ergon synthetic item two",...}
getClipboardItem(3) -> {"text":"Ergon synthetic item one",...}
getClipboardItem({"number": 4}) -> rejected by app policy (would trap inside Get)
getClipboardItem({"number": 0}) -> rejected by app policy
getClipboardItem({"number": "1"}) -> rejected by schema
getClipboardItem({}) -> rejected by schema
coteditor countWords -> Words: 4 (same Codex session)
```

| Run | startupMs | discoveryMs | firstCallMs | warmMs |
| --- | --- | --- | --- | --- |
| Maccy alone | 1776 | 1 | 3 | 2, 1 |
| CotEditor and Maccy | 8566 | 17 | 7 | 1, 1 |

Startup includes Codex start and launching every configured server. The two-app run includes the first launch of a freshly built CotEditor host. These numbers exclude model selection and build time. Maccy's first build takes about 2.5 minutes, mostly dependencies.

## Gaps found, reported to core

1. Ergon MCP emits `structuredContent` and `outputSchema` only for scalars and arrays of scalars. An App Intent that returns an entity loses its typed result.
2. `AppIntentAdapter.read` needs the intent's value to conform to `ActionOutput`. A `map:` step would remove the 20-line conformance.
3. Connect `verify` compares scalar `expected` values only, so [check_codex.py](check_codex.py) is example-local and compares parsed JSON.
4. The `mcp` entry point is a 32-line shim here. Core's `serveIfRequested` should replace it.

Not tested: Claude Desktop, a live connection to a running Maccy, writes (`Delete`, `Clear`, `Select`).
