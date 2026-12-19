# Set up Cursor

This page is written by `scripts/render-guides.sh` from [connect.md](../connect.md), [local-catalog.md](../local-catalog.md) and a recorded run of `ergon connect`. Edit those, not this file.

## Connect

In the project folder of an app that `ergon init` has set up:

```sh
ergon connect cursor
```

It shows the change to `~/.cursor/mcp.json` as a diff, asks, keeps a backup beside the file, and writes. `--dry-run` only shows the diff.

Then: Open Cursor Settings > MCP and check that the server is on.

## What it writes

One entry named `ergon`. It reaches every app you allowed with `ergon catalog allow`. This is what a run on an empty config adds, with the path of your `ergon` in place of `/path/to/ergon`:

```json
{
  "mcpServers": {
    "ergon": {
      "command": "/path/to/ergon",
      "args": ["catalog", "mcp"]
    }
  }
}
```

To add it by hand, put those lines in the file. To connect one app on its own instead of the catalog, run `ergon connect cursor --per-app`.

## Allow this client only

```sh
ergon catalog allow <app> --client cursor
```

`--client cursor` matches the name Cursor sends when it connects: `Cursor` (CLI), `cursor-vscode` (editor). How that name is known: CLI recorded from cursor-agent 2026.11.22 ([Clients](../local-catalog.md#clients)); the editor's name is not checked here. `cursor` matches both. A client names itself, so this is a way to choose what each client sees, not a security boundary.

## How far this was tested

`ergon connect` was run against Codex in a real session. For Claude Desktop, Claude Code, Cursor and Gemini CLI the file is written in the documented shape and covered by tests, and those clients were not started to confirm it. The exact statement is in [connect.md](../connect.md#ergon-connect).

## When it does not work

Run `ergon doctor` in the project folder. Each line it prints for Cursor has a name in brackets; look it up in [troubleshooting](../troubleshooting.md).
