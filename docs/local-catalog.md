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
| `ergon catalog allow <app-id> [--client name] [--writes] [--only tool]...` | Allows the app's reads, plus writes with `--writes`, or only the named tools. |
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

`--client codex` limits a grant to clients whose `clientInfo.name`, folded to lowercase letters, digits and hyphens, is `codex` or starts with `codex-`. Codex 0.172 sends `codex-mcp-client`. For that client, a client grant replaces the every-client grant.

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
[{"id": "timesheet", "name": "Timesheet", "tools": 1, "running": false}]
```

`tools` counts the allowed tools. `running` is true when a process runs the app's executable and was neither started as `<binary> mcp` nor by `ergon catalog mcp`. The call starts no app.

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
| `tools[].exposedName` | The catalog name, or `null` when it would exceed 64 characters. |
| `tools[].allowedFor` | `*` for every client and client keys, sorted. Empty: not served. |
| `problems` | Entry files that were ignored, with the reason. |

The test `listJSONFollowsTheDocumentedShape` checks these keys.

## Codex and `tools/list_changed`

Codex 0.172 re-lists a server after `notifications/tools/list_changed` only with the feature `features.mcp_tool_list_changed = true`, which is marked under development and off by default ([features](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/features/src/lib.rs), [refresh](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/codex-mcp/src/connection_manager.rs)). Without it, an open session keeps its first list; calls by name still reach the catalog, which checks the allowlist on each call, and a new session sees the change. With it, an open session saw each allow and deny ([evidence](../Connect/examples/clients/evidence-catalog/README.md)).
