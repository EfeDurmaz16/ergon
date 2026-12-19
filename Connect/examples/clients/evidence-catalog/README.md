# One catalog entry: two clients, three apps

## Two clients ([two_clients.py](two_clients.py))

The same `ergon catalog mcp`, started through [catalog-tap.sh](catalog-tap.sh) so what each client sends is on record, served a real Codex 0.172 `app-server` (no model turn, temporary `CODEX_HOME`) and Claude Code 2.1.340 (`claude -p --model haiku`, subscription login, [two-clients-claude-mcp.json](two-clients-claude-mcp.json) with `--strict-mcp-config`, `--setting-sources project`, `--no-session-persistence`, from an empty folder). Results: [two-clients.json](two-clients.json); Codex frames: [two-clients-transcript.jsonl](two-clients-transcript.jsonl); Claude Code turns: [claude-1-codex-only.jsonl](claude-1-codex-only.jsonl), [claude-2-claude-allowed.jsonl](claude-2-claude-allowed.jsonl) (the init event is trimmed to the ergon tools).

| Step | Codex | Claude Code |
| --- | --- | --- |
| `allow timesheet`, `allow coteditor --client codex` | lists `coteditor__*` and `timesheet__hoursLogged`; `countWords` returns `Words: 4` | loads `ergon_apps` and `timesheet__hoursLogged` only; the model calls `ergon_apps` and answers `timesheet` |
| `allow coteditor --client claude-code` | unchanged | loads `coteditor__countWords` and `coteditor__inspectLineEndings`; the model calls `countWords` and answers `Words: 4` |
| `deny coteditor --client codex` | open session drops `coteditor__*`; a call by name gets `-32602` with `unknown_tool` | |

`clientInfo.name` sent: Codex `codex-mcp-client` 0.172.0, Claude Code `claude-code` 2.1.340. The MCP servers recorded in `~/.claude.json` (user and per project) and `~/.codex/config.toml` hashed the same before and after. Claude Code left an empty `~/.claude/projects/<temp folder>/memory` folder for the temporary working folder, which was removed after the run. No app window or approval UI opened; every process the script started exited.


## Claude Code on MCP 2026-07-28 ([claude-modern-transcript.jsonl](claude-modern-transcript.jsonl))

Claude Code 2.1.340, `claude mcp list` with a fake `HOME` and `CLAUDE_CONFIG_DIR`, no model turn, a temporary catalog with Timesheet allowed for `claude-code` (reads only). The entry pointed at a wrapper that recorded both directions. The `server/discover` probe gets a `DiscoverResult`, so Claude Code stays on 2026-07-28: `subscriptions/listen` (acknowledged for tools and resources), `server/discover`, `tools/list` (`ergon_apps`, `timesheet__hoursLogged`, granted by the per-request client name), and the stream's completion result when the check ends. No `initialize`. The real `~/.claude.json` holds none of the fake paths.

## Lazy exposure ([lazy_codex.py](lazy_codex.py))

Codex 0.172 `app-server`, no model turn, entry `ergon catalog mcp --lazy` ([lazy-config.toml](lazy-config.toml)), the three apps from tonight registered with `ergon catalog register` and allowed for reads only. Results: [lazy.json](lazy.json), frames: [lazy-transcript.jsonl](lazy-transcript.jsonl). Config hashed identical before and after each session; `~/.codex/config.toml` hashed identical too.

| Step | Session A, `features.mcp_tool_list_changed = true` | Session B, feature off |
| --- | --- | --- |
| Start | `ergon_activate`, `ergon_apps`, `ergon_search` | the same three |
| `ergon_search` "count words" / "clipboard item" | `coteditor__countWords`, `coteditor__inspectLineEndings` / `maccy-testing__getClipboardItem`, no app started | |
| `ergon_activate` | `["coteditor"]`: the open session re-lists and gains `coteditor__*` | `["maccy-testing"]`: the list stays at three tools |
| Call by name | `coteditor__countWords` gives `Words: 4`; `timesheet__hoursLogged`, never activated, gives `5` and joins the list | `maccy-testing__getClipboardItem`, not listed, still gives `{"text":"İkinci uygulama: Maccy"}` through `mcpServer/tool/call` |
| `ergon_activate ["nobody"]` | `isError`, `Not an app this client may use` | |

So Codex follows lazy mode only with the feature on. Without it, a call by name still works through the app-server API; whether a model offers a tool it was not listed is up to the client, so lazy mode with the feature off is not recommended.

## Three apps in one open session ([three_apps.py](three_apps.py))

One `codex app-server` session stayed open while apps were added, allowed and denied. Config: [three-apps-config.toml](three-apps-config.toml), with `features.mcp_tool_list_changed = true`. Results: [three-apps.json](three-apps.json), frames: [three-apps-transcript.jsonl](three-apps-transcript.jsonl). Config hash identical before and after.

| Step | Codex lists | Call result |
| --- | --- | --- |
| Empty catalog | `ergon_apps` | |
| Allow Timesheet | + `timesheet__hoursLogged` | `5` |
| Register Maccy, not allowed | unchanged | `Unknown tool` |
| Allow Maccy | + `maccy-testing__getClipboardItem` | `{"text":"İkinci uygulama: Maccy"}` |
| `register --server coteditor`, `allow coteditor --client codex` | + `coteditor__countWords`, `coteditor__inspectLineEndings` | `Words: 4`, `LF: 1, CRLF: 1` |
| `ergon_apps` | | three apps, tool counts, `running: false` |
| `deny coteditor --client codex`, `allow coteditor --client claude` | CotEditor gone for Codex | `Unknown tool` |
| `allow timesheet --writes` | + `timesheet__logMinutes` | `isError`: `Timesheet is not running. Open Timesheet to approve this write.` The timesheet file was not created; hours still `5`. |

The write step is the headless denial: the app is closed, so nobody can approve, and Timesheet's own `mcp` refuses. No app window or approval panel was opened in any run. Timesheet's write comes from one `ergon add ... --write` on a `TimesheetLog.logMinutes` method added to the scratch copy for this proof. The CotEditor host is `Examples/CotEditor/Host`, a hand-written stdio server, built from the pinned upstream sources.

[list-changed/](list-changed/) is the two-app run below with the same feature on: the open session lists Maccy after `allow` and drops it after `deny`.

# Earlier: one Codex entry, two Ergon apps

Record of a run on 2026-12-18, macOS 27.2.1, Codex CLI 0.172.0, branch `claude/project-thread-8w3z08-catalog`. All data is synthetic.

- **Apps.** `Examples/Timesheet` bound with one `ergon add ... --read` (tool `hoursLogged`), and the Maccy example built from its pinned sources (tool `getClipboardItem`, run as `Maccy mcp enable-testing`, so history is the three synthetic items). Both rebuilt on this branch's ErgonMCP.
- **Client config.** One entry, `ergon catalog mcp`. [codex-config.toml](codex-config.toml) for the app-server run, [model-config.toml](model-config.toml) for the model turns. Each was hashed before the first call and after the last: unchanged ([run.json](run.json) `configUnchanged`, [model-config-hash.txt](model-config-hash.txt)). `~/.codex/config.toml` and `~/.codex/auth.json` were hashed before and after both runs: unchanged.
- **Isolation.** Every run used a new temporary home for `CODEX_HOME`, the catalog (`ERGON_CATALOG_DIR`), receipts and the apps' Application Support. `ERGON_LOCAL=1`.

## App-server run, no model ([run.py](run.py))

Frames are in [transcript.jsonl](transcript.jsonl), results in [run.json](run.json).

| Step | Result |
| --- | --- |
| Register and allow Timesheet, session A lists | `timesheet__hoursLogged` only |
| A calls `timesheet__hoursLogged {"project":"Acme"}` | `structuredContent.value` = `5` |
| Register Maccy, not allowed yet; A calls `maccy-testing__getClipboardItem {"number":1}` | `-32602 Unknown tool`. Maccy is not started. |
| `ergon catalog allow maccy-testing`; A calls it again | `{"text":"İkinci uygulama: Maccy"}` |
| A calls it with `{"number":4}` | Maccy's own policy refuses: `isError`, `Tool call failed.`, the same result object `Maccy mcp` returns when called directly |
| A lists again after the allow | still one tool: Codex kept its list for the open session |
| New session B with the same config lists, then calls both | both tools; `5` and `{"text":"Ergon synthetic item two"}` |
| `ergon catalog deny maccy-testing`, new session C | lists Timesheet only; the Maccy call is `Unknown tool` |

## Model turns with ChatGPT sign-in ([model-turn.sh](model-turn.sh))

Two `codex exec` runs, no API key: `auth.json` is copied into the temporary home and removed after. The prompts and tool results went to the model provider.

- [turn1.jsonl](turn1.jsonl): only Timesheet allowed. The model called `timesheet__hoursLogged {"project":"Acme"}`, got `5`, and reported one tool.
- Then `ergon catalog register` Maccy and `allow`, no config change.
- [turn2.jsonl](turn2.jsonl): the model called `maccy-testing__getClipboardItem {"number":1}`, got `{"text":"İkinci uygulama: Maccy"}`, and listed both tools.

## Reproduce

```sh
python3 -I two_clients.py <ergon> <Timesheet binary> <CotEditor host binary> <out dir>
python3 -I three_apps.py <ergon> <Timesheet binary> <Maccy binary> <CotEditor host binary> <out dir>
python3 -I lazy_codex.py <ergon> <Timesheet binary> <Maccy binary> <CotEditor host binary> <out dir>
python3 -I run.py <ergon> <Timesheet binary> <Maccy binary> <out dir>
./model-turn.sh <ergon> <Timesheet binary> <Maccy binary> <out dir>
```

Pass resolved absolute paths. Paths in these files are replaced by `$PROOF` (the temporary home), `$APPS` (the folder holding the two app projects) and `$ERGON_BIN`.

## Not covered

Claude Desktop (not launched), an approved write, `--launch` with a real app (tested headlessly with a fake app only), and a running GUI app (so `running: true` and the open or quit restart were checked in unit tests only). Without `features.mcp_tool_list_changed`, Codex keeps an open session's first list; see [docs/local-catalog.md](../../../../docs/local-catalog.md#codex-and-toolslist_changed).
