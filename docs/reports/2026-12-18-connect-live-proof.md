# Live proof: doctor, connect and bundle (2026-12-18)

One Mac, macOS 27.2, Swift 6.4.4, Codex CLI 0.172.0. Everything ran in a scratch folder (`$S`) with `HOME=$S/home`, `ERGON_CATALOG_DIR=$S/catalog` and `ERGON_RECEIPTS_DIR=$S/receipts`. No real client config was written and no client app was started.

## Steps

1. `./scripts/install.sh --prefix $S/prefix` installed `ergon` from this branch.
2. A copy of `Examples/Timesheet` got one read: `ergon add '...#Timesheet.hoursLogged(on:)' --read --example '{"project":"Acme"}' --expect '5'`.
3. `ergon doctor` before the build named `app_not_built` and `catalog_not_registered`, each with its fix. After `swift build`, `ergon catalog register` and `ergon catalog allow timesheet` it reported no failure and no warning.
4. `ergon connect codex --yes` against a `config.toml` holding one line (`model = "gpt-5.6"`) appended the `[mcp_servers.ergon]` table and wrote a backup beside it.
5. The real Codex read that file: `CODEX_HOME=$S/home/.codex codex mcp list`.
6. One real Codex turn with the subscription login (no API key) called the tool through the catalog entry.
7. `ergon bundle` wrote `timesheet.mcpb`; the unpacked launcher answered `initialize`.

## What Codex saw

Step 5:

```
Name   Command               Args         Env  Cwd  Status   Auth
ergon  $S/prefix/bin/ergon   catalog mcp  -    -    enabled  Unsupported
```

Step 6. Codex ran with its real home, so that Efe's config stayed untouched and the login was available. The entry was passed with `-c` overrides holding the same command and arguments that step 4 wrote, plus the scratch catalog in `env`:

```
codex exec --skip-git-repo-check --sandbox read-only --json \
  -c 'mcp_servers.ergon.command="$S/prefix/bin/ergon"' -c 'mcp_servers.ergon.args=["catalog","mcp"]' ...
```

```json
{"type":"item.completed","item":{"type":"mcp_tool_call","server":"ergon","tool":"timesheet__hoursLogged","arguments":{"project":"Acme"},"result":{"content":[{"type":"text","text":"5"}],"structured_content":{"value":5}},"error":null,"status":"completed"}}
{"type":"item.completed","item":{"type":"agent_message","text":"5"}}
```

Step 7, the unpacked bundle through `/bin/sh server/launch.sh`:

```json
{"id":1,"jsonrpc":"2.0","result":{"_meta":{"dev.ergon/sdk":{"version":"0.1.0"}},"capabilities":{"tools":{}},"protocolVersion":"2025-11-25","serverInfo":{"name":"Timesheet","version":"0.1.0"}}}
```

## Not proven

- Claude Desktop, Claude Code and Cursor were not started. Their config files are written in the documented shape and tested against a throwaway home only.
- No `.mcpb` was installed in Claude Desktop, and the official `mcpb validate` was not run. Whether Claude Desktop keeps the executable bit when it unpacks a bundle is unknown; the launcher runs through `/bin/sh` and restores the bit on an embedded executable for that reason.
- Step 6 did not load the file from step 4 in the same process. Step 5 shows Codex parses that file; step 6 shows the same entry works in a real turn.
- `--live-list` was tested as a text edit and with a TOML parser. It was not checked in an open Codex session here; the catalog session did that.
