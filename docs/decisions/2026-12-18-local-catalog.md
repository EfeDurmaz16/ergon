# The local catalog: one client entry for every allowed app

Goal: a client discovers and calls the actions of known and permitted apps through one flow, so a client team writes no integration per app, while each app's developer decides the actions, their scope and the approval policy. MCP is the first transport.

## What was built

| Piece | Where | What it does |
| --- | --- | --- |
| App entry | `ErgonMCP/CatalogEntry.swift` | An app built with Ergon writes `apps/<id>.json` (id, name, the command that starts its `mcp`, its selected tools with read or write) when it launches normally, or on `<App> mcp --register`. Only when missing or changed. A failed write never fails the launch. |
| Catalog directory | both packages | `~/Library/Application Support/Ergon/Catalog`, or `$ERGON_CATALOG_DIR`. |
| Allowlist | `Tools/Sources/ErgonCatalog/Store.swift` | `allowed.json`, written only by `ergon catalog allow` and `deny`. A grant pins the app's command and each tool's effect. |
| Aggregator | `Tools/Sources/ErgonCatalog/CatalogServer.swift` | `ergon catalog mcp`: one stdio MCP server. Lists allowed tools as `<app>__<tool>`, starts each app's own `mcp` on first use and forwards calls unchanged. |
| CLI | `ergon catalog list / register / allow / deny / mcp` | |

The aggregator lives in the Tools package, not the library, so apps that depend on Ergon still never resolve swift-syntax and gain no new code path beyond writing their entry.

## Decisions

- **New apps are denied.** Registering grants nothing. Any process running as the user can write an entry, so an entry is a claim, not consent. The user's `allow` is the consent.
- **`allow` grants reads only.** `--writes` adds writes, `--only <tool>` narrows. Writes are still approved per call in the app, but a menu-bar app denies every write and a user should opt in to a client being able to ask at all.
- **A grant pins the command and the tool effects.** If the app re-registers with another binary path, the grant stops applying. A tool added later is hidden until allowed. A read that turns into a write is hidden. The aggregator also re-checks the effect against the app's live `tools/list` before each call.
- **The app keeps its policy.** The aggregator only chooses which app and tool may be reached. Arguments and results pass through untouched, so the app's input limits, `--check` hooks, live-socket relay and in-app approval sheet run exactly as with a direct entry. A refusal from the app comes back unchanged.
- **Names are `<app>__<tool>`.** App ids are kebab case with no `_`, so the first `__` always splits. Names over 64 characters are left out.
- **Changes apply on the next call.** The allowlist is read from disk on every list and call, so `deny` stops the next call. The server polls the catalog every second, sends `notifications/tools/list_changed` and stops processes of apps no longer allowed.
- **One broken app does not hide the others.** It is left out of the list and logged to stderr.

## Proven

All with Codex CLI 0.172.0 on this Mac, synthetic data, isolated homes. Evidence: [evidence-catalog](../../Connect/examples/clients/evidence-catalog/README.md).

- Codex configured with **only** the `ergon catalog mcp` entry called Timesheet's `hoursLogged` and got `5`. Then Maccy was registered and allowed with **no client config change** (file hash identical before and after), and Codex called `getClipboardItem` and got `{"text":"İkinci uygulama: Maccy"}`. Shown twice: through `codex app-server` without a model ([run.json](../../Connect/examples/clients/evidence-catalog/run.json), [transcript.jsonl](../../Connect/examples/clients/evidence-catalog/transcript.jsonl)), and through two real `codex exec` model turns on a ChatGPT sign-in, no API key ([turn1](../../Connect/examples/clients/evidence-catalog/turn1.jsonl), [turn2](../../Connect/examples/clients/evidence-catalog/turn2.jsonl)).
- Before `allow`, the Maccy call was refused and Maccy was not started. After `deny`, a new session no longer listed it and the call was refused.
- Maccy's own policy still applied through the catalog: `number: 4` returned the same refusal as `Maccy mcp` called directly.
- `~/.codex/config.toml` and `~/.codex/auth.json` were unchanged. Claude Desktop was not launched.
- Unit tests: registry, allowlist, name rules and forwarding against a fake app (`swift test` in `Tools`, suite `ErgonCatalogTests`; `CatalogEntryTests` in the root package).

## Not proven, only designed

- **Writes approved through the catalog.** A write with nobody to approve it was proven refused (below). An approved write was not run, because it needs the approval sheet on screen.
- **Self-registration on launch.** Tested in unit tests and through `mcp --register`. No GUI app was launched for the proof.
- **Claude Desktop.** Same stdio entry shape; not run.
- **Identity of a registered app.** An entry is trusted by path only. No code signature or team id is checked, and a same-user process can write any entry or the allowlist itself. The allowlist prevents accidental exposure, not a hostile local process.
- **Sandboxed apps.** Their Application Support is inside their container, so they cannot write the shared catalog. They would need `ergon catalog register` or an app group.
- **Cross-app data policy.** Nothing limits which app's output a client may pass to another app. That needs a policy the catalog does not have.

## Update, second round

- **Open Codex sessions.** Codex 0.172 handles `tools/list_changed` only behind `features.mcp_tool_list_changed`, under development and off by default (source links in [the local catalog](../local-catalog.md#codex-and-toolslist_changed)). Our server already sent it correctly. With the feature on, one open session saw every allow and deny. Without it, the workaround stays: calls are checked on each call, and a new session sees the change.
- **Per-client grants.** `allow --client codex` uses the client's `clientInfo.name` (`codex-mcp-client` for Codex). Documented as a visibility preference, not a security boundary.
- **Open and quit.** An allowed app opening or quitting sends `tools/list_changed` and restarts its `mcp` on next use, so a read-only process started while the app was closed does not keep serving after the app opens. Unit tested; no GUI app was opened for the proof.
- **`ergon_apps`**, **`list --json`** and the naming contract are documented in [the local catalog](../local-catalog.md) and pinned by tests.
- **Three apps, one entry, one open session:** Timesheet, Maccy and the CotEditor host (registered with `register --server`), reads only, plus a Timesheet write refused by the app because nobody could approve it. No window or panel was opened. [Evidence](../../Connect/examples/clients/evidence-catalog/README.md).

## Update, third round

- **Two real clients, one catalog.** Codex 0.172 (app-server) and Claude Code 2.1.340 (`claude -p`, subscription login, `--mcp-config` file with `--strict-mcp-config`) ran the same `ergon catalog mcp`. With CotEditor allowed for `codex` only, Claude Code loaded `ergon_apps` and `timesheet__hoursLogged` and its model saw only Timesheet. After `allow coteditor --client claude-code`, its model called `coteditor__countWords` and got `Words: 4`. After `deny --client codex`, Codex lost the tool and a call by name got `unknown_tool`. Claude Code sends `clientInfo.name` `claude-code`; Codex sends `codex-mcp-client`. The MCP servers in `~/.claude.json` and `~/.codex/config.toml` were unchanged. [Evidence](../../Connect/examples/clients/evidence-catalog/README.md#two-clients).
- **Client names.** `--client` takes the names `ergon connect` takes (`codex`, `claude-code`, `claude-desktop`, `cursor`), and each matches what that client sends. A test fails when `connect` gains a client the table lacks.
- **`--launch`.** `allow --writes --launch` opens a closed app for a write (`open -b <bundle id>`), waits for a new live socket for 30 s at most, restarts the app's `mcp` so it relays, then forwards. The grant pins the bundle id, app path and socket. Tested headlessly with a fake app that binds a socket; no real app was opened.
- **`ergon_apps`** now names each app's writes and `writesWhenClosed` (`fail`, `open`, `run`, `none`).
- **Error codes.** The catalog's own refusals use `dev.ergon/error` codes (`unknown_tool`, `launch_failed`, `launch_timeout`, `app_unreachable`); app results pass through unchanged.
- **Codex `features.mcp_tool_list_changed`** is documented as optional, with its under-development caveat.

## Update, fourth round

- **File contract.** `apps/<id>.json` and `allowed.json` are documented field by field with a compatibility rule: new optional fields keep `format: 1`; removals, renames and meaning changes raise it. Golden tests pin the exact bytes both writers produce, and a test shows `grant.launch` is ignored by a reader that knows only `{command, tools}`.
- **`--launch` opens in front.** The approval sheet does not activate the app (only the standalone panel does), so `open -g` would hide the prompt.
- **Readiness is a connect probe** now that the live socket serves several clients (PR 10). A stale socket file no longer counts.

## Open questions for Efe

Decided: no writes by default, registration on launch with an opt-out, signature pinning later.

1. A Claude Desktop check by hand, with the same single entry, to confirm it sends `claude-ai`.
2. An approved write through the catalog, run by hand with the app open, and one with `--launch` on a closed app.
