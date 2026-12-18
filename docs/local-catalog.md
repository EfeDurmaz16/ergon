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
| `ergon catalog list [--json]` | Registered apps, their tools, who may use each, and whether each app is open. |
| `ergon catalog mcp` | The stdio MCP server the client starts. |

Files live in `~/Library/Application Support/Ergon/Catalog`, or `$ERGON_CATALOG_DIR`: `apps/<app-id>.json` written by apps, `allowed.json` written only by `allow` and `deny`.

## Rules

- **Deny by default.** A registered app is not served until `allow`. Registering grants nothing.
- **A grant pins the command and each tool's effect.** A moved or replaced binary voids the grant. A tool added later stays hidden until allowed. A read that becomes a write is hidden.
- **The app keeps its policy.** Arguments and results pass through unchanged. Input limits, checks and in-app write approval run in the app. A write that nobody approves fails in the app.
- **Changes apply at once.** The allowlist is read on every list and call. The server checks every second and sends `notifications/tools/list_changed` when the allowlist or a registration changes, or an allowed app opens or quits. On open or quit it also restarts that app's `mcp` process on next use, because an app's `mcp` decides at launch whether to relay to the open app.

## Per-client grants

`--client codex` limits a grant to clients whose `clientInfo.name`, folded to lowercase letters, digits and hyphens, is `codex` or starts with `codex-`. For that client, a client grant replaces the every-client grant.

Use the names `ergon connect` takes. Each also matches the name that client sends:

| `--client` and `ergon connect` | `clientInfo.name` sent | Source |
| --- | --- | --- |
| `codex` | `codex-mcp-client` | Recorded from Codex 0.172 ([two-clients.json](../Connect/examples/clients/evidence-catalog/two-clients.json)) |
| `claude-code` | `claude-code` | Recorded from Claude Code 2.1.340 (same file) |
| `claude-desktop` | `claude-ai` | Not checked here |
| `cursor` | `cursor-vscode` | Not checked here |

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
  "writes": ["timesheet__logMinutes"], "writesWhenClosed": "fail"}]
```

`tools` counts the allowed tools. `running` is true when a process runs the app's executable and was neither started as `<binary> mcp` nor by `ergon catalog mcp`. `writes` names the allowed writes. `writesWhenClosed` says what a write does while the app is closed, so a model can tell the user before it calls:

| Value | Meaning |
| --- | --- |
| `fail` | The app approves writes in its window. The call fails with `app_not_running` until the user opens it. |
| `open` | Allowed with `--launch`: the catalog opens the app, then the app asks the user. |
| `run` | The app registered no live socket, so its own `mcp` process handles the write. |
| `none` | No write is allowed. |

Every write still asks the user in the app. The call starts no app.

## Opening a closed app for a write

`ergon catalog allow <app-id> --writes --launch` lets a write reach a closed app. On such a write the catalog:

1. runs `open <app path>` while that bundle is there, else `open -b <bundle id>`. The path opens the exact copy that registered: LaunchServices resolves no bundle id for an app under /tmp, and every `ergon build` copy shares one `.ergon-test` id;
2. waits, 30 s at most, until the app's live socket accepts a connection. The probe connects and closes at once; the app serves several clients, so it takes no slot. A socket file left by a crash refuses, so it does not count;
3. restarts the app's `mcp` process, which decided at start that the app was closed, so it now relays;
4. forwards the call. The app asks the user as usual.

The app opens in front, not with `open -g`: the approval prompt is a sheet on the app's window, and the sheet does not bring the app forward by itself (only the standalone panel of an app without a visible window does). Opened in the background, the prompt would wait behind other windows.

Reads never open an app. The grant pins the bundle id, app path and socket from the entry. If the app re-registers with others, its reads and writes stay allowed and the opening stops until `allow --launch` runs again. `--launch` is refused for an entry without a live socket or without a way to open it, and without a write in the grant. An app built with Ergon records `bundleID`, `appPath` and `socket` itself when it runs inside an `.app` bundle with a live socket.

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

Keys are written sorted, two-space pretty-printed, with a final newline; files are mode 0600. `FileContractTests` in `Tools` and `theEntryFileIsByteForByteStable` in the root package pin the exact bytes, and `theLaunchGrantIsAdditiveForAnOlderReader` checks that a reader knowing only `{command, tools}` still reads a grant with `launch`.

## Error codes

The catalog passes an app's result through unchanged, `_meta["dev.ergon/error"]` included ([the app's codes](mcp.md#what-a-client-can-rely-on)). Its own refusals use the same scheme:

| Code | Where | Meaning | Did anything run? |
| --- | --- | --- | --- |
| `unknown_tool` | JSON-RPC error `-32602`, in `error.data["dev.ergon/error"].code` | Not registered, not allowed for this client, or changed since it was allowed | No |
| `launch_failed` | `_meta`, with `isError` | `--launch`: `open` failed | No |
| `launch_timeout` | `_meta`, with `isError` | `--launch`: the app was not ready in time | No |
| `app_unreachable` | `_meta`, with `isError` | The app's `mcp` did not answer or exited | Unknown for a write: check the app |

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
      "socket": "/var/folders/.../T/ergon-501/Timesheet.sock",
      "launchFor": [],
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
| `tools[].exposedName` | The catalog name, or `null` when it would exceed 64 characters. |
| `tools[].allowedFor` | `*` for every client and client keys, sorted. Empty: not served. |
| `problems` | Entry files that were ignored, with the reason. |

The test `listJSONFollowsTheDocumentedShape` checks these keys.

## Codex and `tools/list_changed`

The setting below is optional. Codex marks it under development, so it may change or go away in a later Codex release.

Codex 0.172 re-lists a server after `notifications/tools/list_changed` only with the feature `features.mcp_tool_list_changed = true`, which is marked under development and off by default ([features](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/features/src/lib.rs), [refresh](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/codex-mcp/src/connection_manager.rs)). Without it, an open session keeps its first list; calls by name still reach the catalog, which checks the allowlist on each call, and a new session sees the change. With it, an open session saw each allow and deny ([evidence](../Connect/examples/clients/evidence-catalog/README.md)).
