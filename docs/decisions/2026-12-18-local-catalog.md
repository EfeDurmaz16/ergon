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

- **An open Codex session seeing a new app.** Codex kept its tool list in the open session after the allow. The call by name still worked, and a new session listed both. Whether Codex 0.172 ignores `tools/list_changed` or never received it was not checked. A model only sees new apps in a new session.
- **Writes through the catalog.** Both proof tools are reads. Forwarding is the same code path, and the unit test forwards a write and relays the app's denial, but no in-app approval sheet was shown through the catalog.
- **Self-registration on launch.** Tested in unit tests and through `mcp --register`. No GUI app was launched for the proof.
- **Claude Desktop.** Same stdio entry shape; not run.
- **Identity of a registered app.** An entry is trusted by path only. No code signature or team id is checked, and a same-user process can write any entry or the allowlist itself. The allowlist prevents accidental exposure, not a hostile local process.
- **Sandboxed apps.** Their Application Support is inside their container, so they cannot write the shared catalog. They would need `ergon catalog register` or an app group.
- **Cross-app data policy.** Nothing limits which app's output a client may pass to another app. That needs a policy the catalog does not have.

## Open questions for Efe

1. Should `allow` include writes by default? Chosen: no.
2. Should a normal launch register the app (chosen, opt out with `registerInCatalog: false`), or only `mcp --register` and `ergon catalog register`?
3. Should the grant also pin the binary's code signature (team id) once apps are signed?
4. Should `ergon add` stop printing per-app client entries and print only the catalog flow?
5. A Claude Desktop check by hand, with the same single entry.
