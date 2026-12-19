# Set up Gemini CLI

This page is written by `scripts/render-guides.sh` from [connect.md](../connect.md), [local-catalog.md](../local-catalog.md) and a recorded run of `ergon connect`. Edit those, not this file.

## Connect

In the project folder of an app that `ergon init` has set up:

```sh
ergon connect gemini
```

It shows the change to `~/.gemini/settings.json` as a diff, asks, keeps a backup beside the file, and writes. `--dry-run` only shows the diff.

Then: Start a new Gemini CLI session, then run /mcp to see it.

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

To add it by hand, put those lines in the file. To connect one app on its own instead of the catalog, run `ergon connect gemini --per-app`.

## Allow this client only

```sh
ergon catalog allow <app> --client gemini
```

`--client gemini` matches the name Gemini CLI sends when it connects: `gemini-cli-mcp-client`. How that name is known: Read from the Gemini CLI source (`packages/core/src/tools/mcp-client.ts`, 2026-12-19); not recorded from a running Gemini CLI. A client names itself, so this is a way to choose what each client sees, not a security boundary.

## How far this was tested

`ergon connect` was run against Codex in a real session. For Claude Desktop, Claude Code, Cursor and Gemini CLI the file is written in the documented shape and covered by tests, and those clients were not started to confirm it. The exact statement is in [connect.md](../connect.md#ergon-connect).

## When it does not work

Run `ergon doctor` in the project folder. Each line it prints for Gemini CLI has a name in brackets; look it up in [troubleshooting](../troubleshooting.md).
