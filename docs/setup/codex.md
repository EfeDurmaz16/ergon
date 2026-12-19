# Set up Codex

This page is written by `scripts/render-guides.sh` from [connect.md](../connect.md), [local-catalog.md](../local-catalog.md) and a recorded run of `ergon connect`. Edit those, not this file.

## Connect

In the project folder of an app that `ergon init` has set up:

```sh
ergon connect codex
```

It shows the change to `~/.codex/config.toml`, or `$CODEX_HOME/config.toml` as a diff, asks, keeps a backup beside the file, and writes. `--dry-run` only shows the diff.

Then: Start a new Codex session. Running sessions keep the old list.

## What it writes

One entry named `ergon`. It reaches every app you allowed with `ergon catalog allow`. This is what a run on an empty config adds, with the path of your `ergon` in place of `/path/to/ergon`:

```toml
[mcp_servers.ergon]
command = "/path/to/ergon"
args = ["catalog", "mcp"]
startup_timeout_sec = 30
```

To add it by hand, put those lines in the file. To connect one app on its own instead of the catalog, run `ergon connect codex --per-app`.

## Allow this client only

```sh
ergon catalog allow <app> --client codex
```

`--client codex` matches the name Codex sends when it connects: `codex-mcp-client`. How that name is known: Recorded from Codex 0.172 ([two-clients.json](../../Connect/examples/clients/evidence-catalog/two-clients.json)). A client names itself, so this is a way to choose what each client sees, not a security boundary.

## See new apps without a new session

`ergon connect codex --live-list` also sets `features.mcp_tool_list_changed = true`. Without it an open Codex session keeps the tool list it started with. Codex marks that feature as under development, so it may change. See [Codex and `tools/list_changed`](../local-catalog.md#codex-and-toolslist_changed).

## How far this was tested

`ergon connect` was run against Codex in a real session. For Claude Desktop, Claude Code, Cursor and Gemini CLI the file is written in the documented shape and covered by tests, and those clients were not started to confirm it. The exact statement is in [connect.md](../connect.md#ergon-connect).

## When it does not work

Run `ergon doctor` in the project folder. Each line it prints for Codex has a name in brackets; look it up in [troubleshooting](../troubleshooting.md).
