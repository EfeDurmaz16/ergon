# The local catalog

`ergon catalog` lets one MCP client entry reach every Ergon app on this Mac that the user allowed. The client is configured once; apps are added and removed without touching it.

```toml
[mcp_servers.ergon-catalog]
command = "/absolute/path/to/ergon"
args = ["catalog", "mcp"]
startup_timeout_sec = 30
```

## Commands

| Command | What it does |
| --- | --- |
| `ergon catalog register <binary> [args]` | Runs `<binary> mcp [args] --register`. The app writes its own entry. Apps built with Ergon also do this when they launch. |
| `ergon catalog register --server <app-id> <binary> [args]` | For a stdio MCP server that cannot register itself: lists its tools and writes the entry. A tool without `readOnlyHint: true` is a write. |
| `ergon catalog allow <app-id> [--client name] [--writes [--launch]] [--only tool]...` | Allows the app's reads, plus writes with `--writes`, or only the named tools. `--launch`: a write while the app is closed opens it first. |
| `ergon catalog deny <app-id> [--client name]` | Removes every grant for the app, or one client's. The next call fails. |
| `ergon catalog pause <app-id> [--client name]` | Keeps the grant but serves nothing from it: the app leaves that client's lists and a call gets `app_paused`. Without `--client`, the every-client grant. |
| `ergon catalog resume <app-id> [--client name]` | Serves a paused grant again. `allow` also resumes, because it replaces the grant. |
| `ergon catalog status [--json]` | One short view: each app (open, closed or missing), each client's grant (`1 read, 1 write`, `paused`, `allowed for another copy`), and a count of problems. |
| `ergon catalog doctor [--json]` | Every grant that no longer does what the user set, with the code a client gets and one command that fixes it. Exits 1 when it finds a problem. |
| `ergon catalog list [--json]` | Registered apps, their tools, who may use each, and whether each app is open. |
| `ergon catalog mcp [--lazy \| --eager]` | The stdio MCP server the client starts. The flag fixes how it lists tools ([Lazy exposure](#lazy-exposure)). |
| `ergon catalog expose lazy\|eager\|default [--client name]` | Sets how `ergon catalog mcp` lists tools for one client, or for every client. `default` removes the setting. |

Files live in `~/Library/Application Support/Ergon/Catalog`, or `$ERGON_CATALOG_DIR`: `apps/<app-id>.json` written by apps, `allowed.json` written only by `allow`, `deny`, `pause` and `resume` (and the [menu bar app](#ergon-bar-the-menu-bar-app), which calls the same code).

## Tests, self-tests and CI

An app built with Ergon registers itself on every normal launch. A test that launches one, or `ergon`, would otherwise write the developer's own catalog and receipts. So:

- `ERGON_CATALOG_REGISTER=0` skips the registration on launch. `mcp --register` and `ergon catalog register` still write, to `$ERGON_CATALOG_DIR`.
- `ERGON_CATALOG_DIR` and `ERGON_RECEIPTS_DIR` move the catalog and the receipts.
- Inside a test process (XCTest or Swift Testing, the same check that keeps Touch ID off screen in tests), the defaults move to `$TMPDIR/ergon-test-<pid>/`. A process the test starts is not a test process, so the test sets all three variables for it.
- CI sets the three variables for every job and ends with `scripts/check-real-folders.sh check`. Locally, `scripts/check-real-folders.sh run swift test --package-path Tools` does the same.
- The `.realFoldersUntouched` test trait fails a test that changes the real catalog or creates a real `<app>/Ergon` receipts folder.

## Rules

- **Deny by default.** A registered app is not served until `allow`. Registering grants nothing.
- **A grant pins the command and each tool's effect.** A binary registered from another path voids the grant. A tool added later stays hidden until allowed. A tool whose effect changes, a read that becomes a write or the reverse, is hidden until allowed again; the catalog also checks the effect the running app lists, so an app updated before it registers again cannot slip a write through a read grant.
- **An update in place keeps the grant.** Same path, same tools and effects: the grant still applies. The catalog notices that the executable file changed and restarts the app's `mcp` process on the next call, so no call reaches the old version.
- **The app keeps its policy.** Arguments and results pass through unchanged. Input limits, checks and in-app write approval run in the app. A write that nobody approves fails in the app.
- **Changes apply at once.** The allowlist is read on every list and call. The server checks every second and sends `notifications/tools/list_changed` when the allowlist or a registration changes, or an allowed app opens or quits. On open or quit it also restarts that app's `mcp` process on next use, because an app's `mcp` decides at launch whether to relay to the open app.

## Per-client grants

`--client codex` limits a grant to clients whose `clientInfo.name`, folded to lowercase letters, digits and hyphens, is `codex` or starts with `codex-`. For that client, a client grant replaces the every-client grant. When several keys match one client (`codex` and `codex-mcp-client` both match `codex-mcp-client`), each is tried for the app, longest first, and the first that has a grant for that app wins, a paused grant included. A matching key with grants for other apps only does not hide a shorter key's grant for this app.

Use the names `ergon connect` takes. Each also matches the name that client sends:

| `--client` and `ergon connect` | `clientInfo.name` sent | Source |
| --- | --- | --- |
| `codex` | `codex-mcp-client` | Recorded from Codex 0.172 ([two-clients.json](../Connect/examples/clients/evidence-catalog/two-clients.json)) |
| `claude-code` | `claude-code` | Recorded from Claude Code 2.1.340 (same file) |
| `claude-desktop` | `claude-ai` | Not checked here |
| `cursor` | `Cursor` (CLI), `cursor-vscode` (editor) | CLI recorded from cursor-agent 2026.11.22 ([Clients](#clients)); the editor's name is not checked here. `cursor` matches both |
| `gemini` | `gemini-cli-mcp-client` | Read from the Gemini CLI source (`packages/core/src/tools/mcp-client.ts`, 2026-12-19); not recorded from a running Gemini CLI |

`CatalogClientNamesTests` in `Tools` fails when `ergon connect` gains a client this table lacks.

This is a **visibility preference, not a security boundary.** A client names itself, and any local process can claim any name.

## Naming contract

- Catalog tool names are `<app-id>__<tool>`, at most 64 characters. Longer ones are left out.
- An app id is kebab case: lowercase ASCII letters and digits in groups joined by single hyphens, starting with a letter, at most 32 characters, never `_`. The first `__` in a catalog name is therefore always the separator, whatever the tool name holds.
- An Ergon app's id comes from the name it passes to `serveIfRequested`: `Timesheet` is `timesheet`, `MaccyTesting` is `maccy-testing`, a name starting with a digit gets `app-` in front.
- `ergon_apps` is the catalog's own tool. It has no `__`, so no app tool can take its name.

Tests pin both sides: `CatalogEntryTests` in the root package, `NamingContractTests` in `Tools`.

## `ergon_apps`

A read with no arguments. `structuredContent.value` is an array, one item per app this client may use:

```json
[{"id": "timesheet", "name": "Timesheet", "tools": 2, "running": false,
  "writes": ["timesheet__logMinutes"], "writesWhenClosed": "fail", "installed": true}]
```

`tools` counts the allowed tools. `installed` is false when the registered executable is gone (the app was moved or deleted); its calls fail with `app_missing`. `running` is true when a process runs the app's executable and was neither started as `<binary> mcp` nor by `ergon catalog mcp`. `writes` names the allowed writes. `writesWhenClosed` says what a write does while the app is closed, so a model can tell the user before it calls:

| Value | Meaning |
| --- | --- |
| `fail` | The app approves writes in its window. The call fails with `app_not_running` until the user opens it. |
| `open` | Allowed with `--launch`: the catalog opens the app, then the app asks the user. |
| `run` | The app registered no live socket, so its own `mcp` process handles the write. |
| `none` | No write is allowed. |

Every write still asks the user in the app. The call starts no app.

## Resources

The catalog declares `capabilities.resources` with `listChanged: true` and serves one resource per app a client may use: the app's about page (`about:` in [the about resource](mcp.md#the-about-resource)), written by the catalog for that client.

- **Who sees them.** An app's about page is listed and readable exactly when its tools are: this client has a grant for the app with at least one tool, and the app is installed. A client with no grant for an app sees no resource for it. There is no separate grant for resources.
- **What the page says.** The app's own page is free text that names every action the app exposes, the ones this client was not granted included. Free text cannot be filtered safely, so the catalog does not pass it on. It reads the app's page only for its summary (the line under the `# <name>` heading) and writes its own page: that summary, then each granted action under its catalog name (`<app-id>__<tool>`) with the description and write rules from the app's own `tools/list`, filtered by this client's grant. A summary or description that names an action this client was not granted is left out whole, not edited. A tool whose effect changed since the grant is not listed. An action this client was not granted is never named. (`CatalogAbout` in `Tools/Sources/ErgonCatalog`.)
- **App text stays on its line.** The page is the catalog's voice, so the app's name, summary and each action description are folded to one line (every line break and control character becomes a space) and `#`, `\` and a leading `>`, `-`, `*`, `+` or `1.` are escaped. App text can therefore not add a heading or an action line of its own. Test: `anAppDescriptionCannotAddLinesToTheAboutPage`.
- **Only the about page.** An app's other resources are not forwarded, for the same reason: their text cannot be filtered. An app that lists no `ergon://<slug>/about` has no resource through the catalog.
- **Going back.** The rule is reversible in one place: `CatalogServer.readResource` builds the page with `CatalogAbout.text`; returning the app's `contents` there, and listing every resource in `listResources`, restores plain forwarding. The address and routing rules below do not change.
- **Addresses.** The catalog renames each address into its own namespace, `ergon://<app-id>/<path>`, from the app's `ergon://<its own slug>/<path>`. Two apps whose own addresses look alike therefore never collide. Only `ergon://` resources are forwarded.
- **Routing.** `resources/read` picks the app from the app id in the address, asks that app for its current list, and forwards the read only when the list names the same path, with the app's own address. An address of an app this client may not use, a path the app does not list, or any other scheme gets `unknown_resource`, and the app is never asked. No address can reach another app.
- **Closed apps.** A read never opens an app, `--launch` included: the app's `mcp` serves its resources by itself. A moved or deleted app gets `app_missing`; an app whose `mcp` does not answer or exits gets `app_unreachable`, and the next read starts it again.
- **Templates.** Ergon apps have none, so `resources/templates/list` is empty.
- **Changes.** When grants or registrations change, the catalog sends `notifications/resources/list_changed` right after `notifications/tools/list_changed`. A client that does not use resources ignores it.

Tests: `ResourceTests` in `Tools` (`anUngrantedActionIsNeverNamedInTheAbout` checks a reader, a writer, a summary that names an ungranted action, and a client with no grant), and `anAppsAboutIsListedAndReadThroughTheCatalog` against the built `ergon` in the root package.

## Opening a closed app for a write

`ergon catalog allow <app-id> --writes --launch` lets a write reach a closed app. On such a write the catalog:

1. runs `open <app path>` while that bundle is there, else `open -b <bundle id>`. The path opens the exact copy that registered: LaunchServices resolves no bundle id for an app under /tmp, and every `ergon build` copy shares one `.ergon-test` id;
2. waits, 30 s at most, until the app's live socket accepts a connection. The probe connects and closes at once; the app serves several clients, so it takes no slot. A socket file left by a crash refuses, so it does not count;
3. restarts the app's `mcp` process, which decided at start that the app was closed, so it now relays;
4. reads the grant again, and forwards the call only when it still allows this tool for this client with the same command. A pause, a revoke or a narrower grant made while the app was opening stops the call with the same error it would have got at the start, and nothing reaches the app (`aPauseWhileTheAppOpensStopsTheWrite`). The app asks the user as usual.

The app opens in front, not with `open -g`: the approval prompt is a sheet on the app's window, and the sheet does not bring the app forward by itself (only the standalone panel of an app without a visible window does). Opened in the background, the prompt would wait behind other windows.

Reads never open an app. The grant pins the bundle id and app path from the entry; the executable is pinned by the command. If the app re-registers with another bundle or path, its reads and writes stay allowed and the opening stops until `ergon catalog accept <app-id>` follows the new bundle or path and keeps the rest of the grant. A new socket alone, such as after an update of Ergon that names the socket after the executable, keeps the grant: the catalog waits on the socket the app registered last. When the new copy registers no live socket, `accept` refuses that grant and `ergon catalog doctor` offers `allow --writes` without `--launch` instead. `--launch` is refused for an entry without a live socket or without a way to open it, and without a write in the grant. An app built with Ergon records `bundleID`, `appPath` and `socket` itself when it runs inside an `.app` bundle with a live socket.

## File contract

Readers outside `ergon`, such as the in-app access pane, read both files with their own copy of these types and never write them. Both have `"format": 1`.

**Compatibility rule.** A new optional field keeps the format number; a reader ignores keys it does not know. Removing or renaming a field, making one required, or changing what a value means raises `format`. A reader shows a file with another format as "cannot be read" and does not guess. `ergon catalog` ignores such an entry and fails closed on such an allowlist.

**`apps/<app-id>.json`**, written by the app (`ErgonMCP.CatalogEntry`) or by `ergon catalog register --server`:

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `format` | integer | yes | `1` |
| `id` | string | yes | The app id; equals the file name without `.json` |
| `name` | string | yes | The app's server name |
| `command` | array of strings | yes | Absolute executable, then arguments, that start the app's MCP server |
| `sdk` | string | yes | Ergon SDK version, empty for a plain server |
| `tools` | array | yes | Each `{name, effect, description}`, all strings; `effect` is `read` or `write` |
| `bundleID` | string | no | Bundle identifier, when the executable is inside an `.app` |
| `appPath` | string | no | The `.app` path |
| `socket` | string | no | The running app's live socket path |

**`allowed.json`**, written only by `ergon catalog allow` and `deny`:

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `format` | integer | yes | `1` |
| `apps` | object | yes | App id to grant, for every client |
| `clients` | object | no | Client key to (app id to grant). Missing means none |
| grant `command` | array of strings | yes | The command the user allowed; a different registered command voids the grant |
| grant `tools` | object | yes | Tool name to `read` or `write` |
| grant `launch` | object | no | `{bundleID?, appPath?, socket}` from `--launch`. Missing means a write never opens the app |
| `exposure` | object | no | Client key, or `*` for every client, to `lazy` or `eager`, from `ergon catalog expose`. Missing means eager. A value this version does not know is ignored, not an error |
| grant `paused` | boolean | no | `true` from `pause`: the grant is kept and serves nothing. Written only when true; `resume` removes the key. Missing means not paused |

Writers (`allow`, `deny`, `pause` and `resume`) hold an exclusive `flock` on `allowed.json.lock`, an empty file next to it, from the read to the write, and write with an atomic rename. Two writers at once therefore never lose a change, and a reader, which takes no lock, never sees half a file. Any other writer must take the same lock. The lock file is new and optional for readers: the format number did not change and older files read as before.

Keys are written sorted, two-space pretty-printed, with a final newline; files are mode 0600. `FileContractTests` in `Tools` and `theEntryFileIsByteForByteStable` in the root package pin the exact bytes, and `theLaunchGrantIsAdditiveForAnOlderReader` checks that a reader knowing only `{command, tools}` still reads a grant with `launch`. `aPausedGrantIsByteForByteStableAndAdditive` pins a paused grant's bytes and checks the same for `paused`.

`paused` is additive under the compatibility rule, so the format stays `1`. Known cost: it fails open for an old reader. A reader that predates it ignores the key and treats the grant as active, so this is acceptable only because every reader of `allowed.json` is in this repository, and each one knows the key: `ergon catalog mcp` serves nothing from a paused grant and refuses calls with `app_paused`; the in-app access pane (`ErgonAccess.CatalogAccess`) shows it as Paused; `ergon doctor` warns `catalog_paused`; `ergon catalog list`, `status`, `doctor` and Ergon Bar show it. ErgonClient reads no file; it gets `app_paused` from the catalog. A new reader must handle `paused` before it ships. Pausing is a visibility preference like per-client grants: each write still asks in the app.

## Error codes

The catalog passes an app's result through unchanged, `_meta["dev.ergon/error"]` included ([the app's codes](mcp.md#what-a-client-can-rely-on)). Its own refusals use the same scheme:

| Code | Where | Meaning | Did anything run? |
| --- | --- | --- | --- |
| `unknown_tool` | JSON-RPC error `-32602`, in `error.data["dev.ergon/error"].code` | Not registered, or not allowed for this client | No |
| `command_changed` | JSON-RPC error `-32602`, in `error.data` | This client's grant is for another command: the app moved, or another copy registered | No |
| `effect_changed` | JSON-RPC error `-32602`, in `error.data` | The tool was allowed as a read and is now a write, or the reverse | No |
| `unknown_app` | `_meta`, with `isError` | Lazy mode: `ergon_activate` named an app this client may not use | No |
| `app_paused` | JSON-RPC error `-32602`, in `error.data` | This client's grant is paused. The app is not started | No |
| `allowlist_unreadable` | JSON-RPC error `-32602` on an app tool; `_meta`, with `isError`, on `ergon_apps` | `allowed.json` is damaged, cannot be read (permissions, a folder in its place, an I/O error) or has another format, so nothing is served | No |
| `app_missing` | `_meta`, with `isError` (JSON-RPC `-32603` on `resources/read`) | The registered executable is gone: moved or deleted | No |
| `unknown_resource` | JSON-RPC error `-32002` on 2025-11-25, `-32602` on 2026-07-28, in `error.data` | `resources/read` of an address this client cannot reach: an app it may not use, a path the app does not list, or not `ergon://` | No |
| `launch_failed` | `_meta`, with `isError` | `--launch`: `open` failed | No |
| `launch_timeout` | `_meta`, with `isError` | `--launch`: the app was not ready in time | No |
| `app_unreachable` | `_meta`, with `isError` (JSON-RPC `-32603` on `resources/read`) | The app's `mcp` did not answer or exited | Unknown for a write: check the app |

## `ergon catalog list --json`

```json
{
  "format": 1,
  "catalog": "/Users/me/Library/Application Support/Ergon/Catalog",
  "apps": [
    {
      "id": "timesheet",
      "name": "Timesheet",
      "command": ["/Applications/Timesheet.app/Contents/MacOS/Timesheet", "mcp"],
      "sdk": "0.1.0",
      "state": "allowed",
      "running": false,
      "bundleID": "com.example.Timesheet",
      "appPath": "/Applications/Timesheet.app",
      "socket": "/var/folders/.../T/ergon-501/Timesheet-1a2b3c4d.sock",
      "launchFor": [],
      "pausedFor": [],
      "tools": [
        {
          "name": "hoursLogged",
          "exposedName": "timesheet__hoursLogged",
          "effect": "read",
          "description": "Hours logged on a project",
          "allowedFor": ["*", "codex"]
        }
      ]
    }
  ],
  "problems": []
}
```

| Field | Meaning |
| --- | --- |
| `format` | `1`. A change that removes or renames a field raises it. |
| `apps[].state` | `allowed` (some grant matches the current command), `not-allowed` (no grant), `command-changed` (grants exist for another command). |
| `apps[].running` | As in `ergon_apps`. |
| `apps[].bundleID`, `appPath`, `socket` | From the app's entry, or `null`. |
| `apps[].launchFor` | `*` or client keys whose grant opens the closed app for a write. |
| `apps[].pausedFor` | `*` or client keys whose grant is paused. Their tools stay in `allowedFor` but are not served. |
| `apps[].installed` | False when the registered executable is gone. |
| `apps[].staleCommands` | Commands of grants that no longer match the registered one, such as the old path of a moved app. |
| `tools[].effectChangedFor` | `*` or client keys whose grant names this tool with the other effect. Not served to them. |
| `unregisteredGrants` | App ids with a grant but no usable entry, such as a deleted app. `deny` removes them. |
| `tools[].exposedName` | The catalog name, or `null` when it would exceed 64 characters. |
| `tools[].allowedFor` | `*` for every client and client keys, sorted. Empty: not served. |
| `problems` | Entry files that were ignored, with the reason. One bad file never hides the others. |

The test `listJSONFollowsTheDocumentedShape` checks these keys.

## `ergon catalog status` and `doctor`

`status` answers "who may use what"; `doctor` answers "what stopped working, and how do I fix it". Both read the files and change nothing. `doctor` exits 1 when it finds a problem, so a script can check it.

| Kind | Severity | Clients get | Fix `doctor` prints |
| --- | --- | --- | --- |
| `allowlist_unreadable` | problem | `allowlist_unreadable` | `mv <allowed.json> <allowed.json>.damaged && ergon catalog allow <app-id>` |
| `entry_unreadable` | problem | (the app is skipped) | open the app again, or `rm -- <entry file>`, with the path of the file itself, quoted for the shell |
| `command_changed` | problem | `command_changed` | `ergon catalog accept <id> [--client c]` |
| `effect_changed` | problem | `effect_changed` | `ergon catalog allow <id> [--client c] --only <tool>` |
| `app_missing` | problem | `app_missing` | open the app from its new place, or `ergon catalog deny <id>` |
| `unregistered_grant` | problem | `unknown_tool` | `ergon catalog deny <id>` |
| `launch_changed` | problem | (a write to the closed app is refused, `app_not_running`) | `ergon catalog allow <id> [--client c] --writes --launch` |
| `paused` | note | `app_paused` | `ergon catalog resume <id> [--client c]` |
| `not_allowed` | note | `unknown_tool` | `ergon catalog allow <id>` (`--writes` when it has only writes) |

`status --json`:

```json
{
  "format": 1, "catalog": "/Users/me/Library/Application Support/Ergon/Catalog",
  "apps": [{"id": "notes", "name": "Notes", "installed": true, "running": false, "tools": 2,
            "grants": [{"client": "codex", "reads": ["look"], "writes": [], "paused": true, "current": true, "opensApp": false}]}],
  "clients": ["codex"], "problems": 0, "notes": 1
}
```

`doctor --json` is `{"format": 1, "catalog", "ok", "findings": [{"severity", "kind", "app", "client", "tool", "code", "message", "fix"}]}`; `app`, `client`, `tool` and `code` may be `null`, and `client` is `*` for the every-client grant. Kinds, codes and keys are stable; messages and fix text may change. `DiagnosisTests` in `Tools` builds a catalog with every kind and pins the codes, the fixes and both JSON shapes.

## Ergon Bar, the menu bar app

`ergon-bar` (in `Tools`, `swift build --product ergon-bar`) is a small menu bar window over the same files. It shows each registered app (open, closed or missing), which AI clients hold which grants (`2 reads, 1 write`, `Paused`, or `Allowed for an older copy`), and the latest receipts of every app. It can allow reads, or reads and writes, for a client; revoke one client's grant; and pause or resume one. Every write still asks in the app.

- **Same files, same lock.** It changes `allowed.json` only through `CatalogStore` (`allow`, `deny`, `setPaused`), under `allowed.json.lock`, so it and `ergon catalog` never lose each other's changes. It never writes `apps/`. It re-reads the files every 2 s while its window is open, so changes from the CLI show up. A running `ergon catalog mcp` sees its changes within a second and sends `list_changed`.
- **Results.** Each receipt row names its result. One that needs a look but changed nothing is orange: `expired, not answered` (nobody answered the prompt in time), `not run` and `interrupted`; `failed` is red; the rest, `denied` included, are grey. Results are matched by name (`BarActivity.Outcome`), so a new one shows as itself.
- **Allow this copy.** For a grant for an older copy, it runs `ergon catalog accept` for that client: the grant keeps its tools, pause and launch, and only the new copy is accepted.
- **Revoke.** Removes that one grant. Revoking "Any client" removes `apps.<id>` only and keeps client grants (`ergon catalog deny <id>` without `--client` removes them all).
- **Receipts.** Each app's folder by the `ergon log` rule (`<app>/Ergon` under Application Support, inside the container for a sandboxed app, or `$ERGON_RECEIPTS_DIR`). When several apps share one folder, as with `ERGON_RECEIPTS_DIR`, it is read once and its rows carry no app name.
- **Code.** All logic is in `ErgonBarKit` (`Bar`, Foundation only) and the views in `ErgonBarUI`; the executable is one `MenuBarExtra`. `ErgonBarTests` covers the model against temporary folders and renders the view offscreen (an `NSHostingView` that is never put in a window) to `/tmp/ergon-bar-render-<pid>/bar.png`.

## Lazy exposure

With many apps, listing every tool floods a client's context. In lazy mode `tools/list` holds three tools, plus the tools of the apps this session activated:

- `ergon_apps`, as in eager mode, with an `active` field per app.
- `ergon_search {query, limit?}` matches the query's words against the app names, action names and descriptions in the registrations (camelCase and snake_case are split, and a word matches the start of a name word, so `invoice` finds `invoiceTotal`). It returns `{app, appName, tool, effect, description, active}`, best first, 10 by default and at most 50. It reads only the catalog files, so it starts no app.
- `ergon_activate {apps: [id]}` adds apps to this session's active set, returns their tool names, and sends `notifications/tools/list_changed` when the set grew. An app this client may not use gets `unknown_app`.

**Rules do not change.** Search and activate see only what this client's grants serve now: a paused, moved, deleted or ungranted app, and a tool whose effect changed, are never found. Lazy mode lists less and refuses nothing more: a granted tool called by name runs (and activates its app), so a client that never re-lists can still use search results. An ungranted call is refused exactly as in eager mode. The active set lives as long as the session; there is no deactivate.

**Default: eager.** Lazy mode only works when a client re-lists after `tools/list_changed`, or lets the model call a tool by a name it was not listed. No client is known by observation to re-list in every mode: Codex does only with `features.mcp_tool_list_changed = true` (off by default, marked under development); Claude Code documents re-listing, but this repo has not observed it; Cursor is assumed not to. A default that silently hides tools from those clients would look like a broken install, so eager stays the default for everyone.

**Picking the mode.** The `--lazy` or `--eager` flag on `ergon catalog mcp` wins (add it to the client's entry; `ergon connect` and `ergon doctor` still treat the entry as the catalog). Without a flag, `exposure` in `allowed.json` decides, by the longest matching client key, then `*`: `ergon catalog expose lazy --client codex`. A running session follows a changed setting on its next `tools/list`; the catalog sends `list_changed` when `allowed.json` changes. Without either, eager.

| Client | Eager | Lazy |
| --- | --- | --- |
| Codex 0.172 | Works. An open session keeps its first list unless the feature below is on | Works with `features.mcp_tool_list_changed = true`: verified live, an activated app's tools join the open session's list ([evidence](../Connect/examples/clients/evidence-catalog/README.md#lazy-exposure-lazy_codexpy)). Without it the list stays at three tools |
| Claude Code 2.1.340 | Works | Documented to re-list tools on `list_changed`, in interactive and `-p` sessions; not observed here |
| Cursor | Works | Assumed not to re-list; use eager |

On 2026-07-28 a lazy list does not grow: that revision says `tools/list` must not change as a side effect of other requests, and keeps no state between requests. There `tools/list` is always the three catalog tools (for the client named in the request), `ergon_activate` returns `active: []` plus `descriptors`, the app's tools with their schemas, and sends no `list_changed`, and `ergon_apps` and `ergon_search` leave `active` out. Each returned tool is called by name as usual. On 2025-11-25 the active set works as above, per connection.

Tests: `LazyTests` and `ExposureFileTests` in `Tools`, and the lazy case in `ModernTests`.

## MCP revisions

`ergon catalog mcp` speaks MCP 2026-07-28 and 2025-11-25 to the client, chosen per request, and 2025-11-25 to every app.

- **2026-07-28.** A request whose `_meta` has `io.modelcontextprotocol/protocolVersion` `2026-07-28` is served on its own, with no `initialize`. It must also carry `io.modelcontextprotocol/clientCapabilities`, or it gets `-32602`. Any other version there gets `-32022` with `data: {supported: ["2026-07-28", "2025-11-25"], requested}`; a client must not fall back after it. Capabilities or `clientInfo` without the version is `-32602` too.
- **Results.** Every result carries `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`. `server/discover`, `tools/list`, `resources/list`, `resources/templates/list` and `resources/read` also carry `ttlMs: 0` and `cacheScope: "private"`: grants, the exposure mode and open apps change at any time and differ by client. `server/discover` returns `supportedVersions`, `capabilities` (`tools` and `resources`, both `listChanged`) and `instructions`.
- **Client name.** Each request names its client in `_meta["io.modelcontextprotocol/clientInfo"].name`; per-client grants, the label the app is told, and the exposure mode follow that name, and nothing carries over from an earlier request. A request without it is served as a client with no name. The revision says such names are for display and should not change behavior; the catalog uses them the same way it uses `initialize`'s name on 2025-11-25, as a label the user grants to, not as proof.
- **`list_changed`.** Only to a `subscriptions/listen` stream that asked for `toolsListChanged` or `resourcesListChanged`, after its `notifications/subscriptions/acknowledged`, with `io.modelcontextprotocol/subscriptionId` in `_meta`. Prompts and per-resource updates are not offered, so the acknowledgment leaves them out. `notifications/cancelled` for the stream's request id ends it with no reply; when the catalog stops, each open stream gets its completion result.
- **Removed there.** `ping` and `initialize` sent with 2026-07-28 `_meta` get `-32601`. An unknown resource is `-32602`, with `unknown_resource` in `data` as before.
- **2025-11-25.** Unchanged: `initialize`, `ping`, plain `list_changed` after `notifications/initialized`, `-32002` for an unknown resource. `server/discover` without a version is `-32601`.
- **One connection, both.** A client may probe with `server/discover` and stay on 2026-07-28, or run `initialize` after the probe; a 2026-07-28 request on a connection that ran `initialize` is still served the 2026-07-28 way.
- **Toward apps.** The catalog starts each app's `mcp` with `initialize` on 2025-11-25 and forwards only `dev.ergon/idempotencyKey` and `dev.ergon/correlationId` from `_meta`.

Tests: `ModernTests` in `Tools`.

## Clients

`ergon connect` writes one entry per client; it has no `env`, so `ergon catalog mcp` gets whatever environment the client passes. Checked on 2026-12-19 with a fake `HOME` (a new `/tmp` folder; the real client configs were not touched), a temporary catalog holding the fake app, and `ergon connect codex claude-code cursor`. To see what each client sends, the entry's command was then pointed at a wrapper that pins `ERGON_CATALOG_DIR` and records both directions; the shape was otherwise unchanged.

| Client | File | Entry `ergon connect` writes | Verified with the real CLI | `list_changed` |
| --- | --- | --- | --- | --- |
| Claude Code 2.1.340 | `~/.claude.json` (or `$CLAUDE_CONFIG_DIR`) | `"mcpServers": {"ergon": {"type": "stdio", "command": "<ergon>", "args": ["catalog", "mcp"]}}` | `claude mcp add --scope user ergon -- <ergon> catalog mcp` writes the same entry plus `"env": {}`; `ergon connect` reads it as already configured. `claude mcp list` and `mcp get` show it Connected. Each health check first sends `server/discover` (protocol `2026-07-28`). The catalog now answers it, and Claude Code stays on 2026-07-28: `subscriptions/listen` (tools and resources), `server/discover` again, then `tools/list`, each naming `claude-code` in `_meta`; no `initialize` ([transcript](../Connect/examples/clients/evidence-catalog/claude-modern-transcript.jsonl)). Before, the catalog answered `-32601` and Claude Code fell back to `initialize`. | Not observed here: a session needs a model turn. Claude Code documents that an interactive session re-fetches tools, prompts and resources on `list_changed`, and `-p` re-fetches tools only ([docs](https://code.claude.com/docs/en/mcp)). |
| Cursor CLI (cursor-agent 2026.11.22) | `~/.cursor/mcp.json` | `"mcpServers": {"ergon": {"command": "<ergon>", "args": ["catalog", "mcp"]}}` (no `type`) | `cursor-agent mcp list` reads it (`not loaded (needs approval)` until `mcp enable ergon`, which writes `~/.cursor/cli-config.json`), then `ready`. `mcp list-tools ergon` lists `ergon_apps`, `fake__echo`, `fake__extra`. It sends `initialize` (`clientInfo.name` `Cursor` 1.0.0, protocol `2025-11-25`), `tools/list` and `resources/list`. It also fetched feature flags over the network (`statsig-cache.json`). | Not observed: each CLI command is one short session. Cursor's forum reports that the editor and CLI do not reliably re-list on `tools/list_changed`; restarting or editing the entry does ([thread](https://forum.cursor.com/t/mcp-notifications-tools-list-changed-not-acted-on-mid-session/161459)). Assume a new session is needed. |
| Codex 0.172 | `~/.codex/config.toml` (or `$CODEX_HOME`) | `[mcp_servers.ergon]` with `command`, `args = ["catalog", "mcp"]`, `startup_timeout_sec = 30` | `codex mcp list` and `mcp get ergon` read it (`enabled`, stdio); these do not start the server. Live sessions were recorded earlier ([evidence](../Connect/examples/clients/evidence-catalog/README.md)). | Verified earlier: only with `features.mcp_tool_list_changed = true` ([below](#codex-and-toolslist_changed)). |
| Gemini CLI (not installed here) | `~/.gemini/settings.json` | `"mcpServers": {"ergon": {"command": "<ergon>", "args": ["catalog", "mcp"]}}` (no `type`), beside the file's other settings | No. The shape and the file are from the Gemini CLI docs (`docs/tools/mcp-server.md`, read 2026-12-19); `gemini mcp add -s user` is documented to write the same object | Not checked |

What this means for a user: after `allow`, `deny`, `pause` or `resume`, Codex with the feature on and an interactive Claude Code session should pick up the change; with Cursor, and with Codex without the feature, start a new session. Calls by name always reach the catalog, which checks the allowlist on every call.

Not covered: the Cursor editor (not launched), Claude Desktop (not launched), and any model turn.

## Codex and `tools/list_changed`

The setting below is optional. Codex marks it under development, so it may change or go away in a later Codex release.

Codex 0.172 re-lists a server after `notifications/tools/list_changed` only with the feature `features.mcp_tool_list_changed = true`, which is marked under development and off by default ([features](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/features/src/lib.rs), [refresh](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/codex-mcp/src/connection_manager.rs)). Without it, an open session keeps its first list; calls by name still reach the catalog, which checks the allowlist on each call, and a new session sees the change. With it, an open session saw each allow and deny ([evidence](../Connect/examples/clients/evidence-catalog/README.md)).

## What you see when...

Each case has a test in `LifecycleTests` (`Tools/Tests/ErgonCatalogTests/LifecycleTests.swift`).

**The app is updated in place.** Nothing changes for the user. The grant still applies. The catalog sees that the executable file changed and starts a new `mcp` process on the next call. If the update changed a tool's effect, see the last case.

**The app is moved.** When the app launches from its new place, it registers again with the new path. `ergon catalog list` shows `registered from another place, not allowed until you run ergon catalog accept <app-id>` and a line `allowed before as: <old command>`. The app's tools leave `tools/list` and `ergon_apps`. A call gets `command_changed`. Until the moved app launches, the entry still names the old path; see "the app is deleted".

**Two copies of one app are installed.** They share one app id and one entry file, so the copy that launched last is the one the catalog sees. A grant pins one copy. While the other copy is the registered one, `list` shows `registered from another place` with the allowed copy's path, and calls get `command_changed`. When the allowed copy launches again, its grant applies again. `ergon catalog accept <id>` moves every grant to the copy registered now and keeps each one as it was: per client, `--only`, writes, pause and launch. The Ergon Bar's "Allow this copy" and `ergon doctor --fix` do the same for one client or every grant. `ergon catalog allow` instead writes a fresh grant from its flags. One client never has both copies.

**The app is deleted while it has grants.** While its entry is still there: `list` shows `allowed, missing (moved or deleted; ...)`, `ergon_apps` shows `"installed": false`, its tools leave `tools/list`, and a call gets `app_missing` with nothing started. If the entry is removed too: `list` ends with `Allowed but not registered: <app-id>`, `list --json` has it in `unregisteredGrants`, and a call gets `unknown_tool`. The grant stays until `ergon catalog deny <app-id>`; an app that registers again with the same command and tools gets it back.

**A registration file is stale or damaged.** A file that is not JSON, is truncated or empty, has another format number, has an id that does not match its name, or has a bad effect is skipped on its own: `list` prints `warning: <file>: ...` and `list --json` puts it in `problems`. Every other app keeps working. A stale binary is the deleted case above. A stale socket, a socket file nobody listens on, counts as closed: without `--launch` the app's own `app_not_running` comes back, with `--launch` the catalog opens the app and waits (`launch_timeout` if it never listens).

**`allowed.json` is damaged, cannot be read, or has another format.** This is the one file everything depends on, so the catalog fails closed and serves nothing. Only a missing file means no grants. `list`, `allow`, `deny`, `pause`, `resume` and the Ergon Bar stop with `... is not a valid allowlist. Fix or remove it.`, `... cannot be read (...). Nothing was changed.` or `allowed.json has format N.`, and write nothing, so the other grants are never saved over. `tools/list` lists only `ergon_apps`, `ergon_apps` fails with `allowlist_unreadable`, and an app call gets `allowlist_unreadable`. Once the file is fixed or removed, the next call works.

**Two `allow` or `deny` runs happen at once.** They take turns on `allowed.json.lock`. Both changes are kept and no reader sees a half-written file.

**The app quits during a session.** A call in flight, or the next one, gets `app_unreachable`. For a write, check the app: it may or may not have run. The next call starts a new `mcp` process, so it works as soon as the app can serve again.

**The app restarts with a new socket.** It registers again with the new socket. Within a second the catalog replaces the app's `mcp` process and sends `notifications/tools/list_changed`. Reads and writes stay allowed. A `--launch` grant pinned the old socket, so `writesWhenClosed` turns from `open` to `fail` until `ergon catalog allow <app-id> --writes --launch` runs again.

**The catalog restarts, or the client does.** The catalog keeps nothing but the two files, so a new `ergon catalog mcp` serves the same apps at once. The open app is not affected.

**A tool changes from read to write in a new version.** The grant pinned the tool as a read, so it no longer covers it. `list` shows the tool as `-; was allowed as a read for <who>, now a write: allow it again`, and `list --json` has `effectChangedFor`. The tool leaves `tools/list`, and a call gets `effect_changed` with nothing run. `ergon catalog allow <app-id>` allows reads only, so it does not cover the write; `allow <app-id> --writes` or `--only <tool>` does. A write that becomes a read also needs a new grant. If the app is updated but has not registered again yet, the catalog compares against the effect the running app lists, and refuses the same way.
