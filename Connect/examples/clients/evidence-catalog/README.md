# One Codex entry, two Ergon apps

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
python3 -I run.py <ergon> <Timesheet binary> <Maccy binary> <out dir>
./model-turn.sh <ergon> <Timesheet binary> <Maccy binary> <out dir>
```

Pass resolved absolute paths. Paths in these files are replaced by `$PROOF` (the temporary home), `$APPS` (the folder holding the two app projects) and `$ERGON_BIN`.

## Not covered

Claude Desktop (not launched), writes through the catalog (both tools are reads), a running GUI app, and whether Codex refreshes an open session on `notifications/tools/list_changed` (it did not show the new tool in session A; the call by name still worked).
