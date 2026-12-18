# Connect Mac apps to Codex and Claude Desktop

An app built with Ergon serves MCP from its own binary when launched as
`MyApp.app/Contents/MacOS/MyApp mcp`. Each app is one stdio entry in the client
settings. Connecting another app adds one entry and changes no client code.

## Generate and check

Run in `Connect/` with Node 22.18 or later. Nothing touches `~/.codex` or
Claude's settings. Files go to a new directory for review.

```sh
node --experimental-strip-types examples/clients/apps.ts doctor /Applications/MyApp.app
node --experimental-strip-types examples/clients/apps.ts settings ./client-settings /Applications/MyApp.app other=/path/Other.app
```

`doctor` launches each binary the way a client does and reports one line per
check: executable, permissions, connection, protocol, server, sdk, tools. It names
the usual failures: missing binary, no executable bit, logs on stdout, a crash
before replying (with the tail of stderr), no reply in time, an unsupported
protocol version, an Ergon SDK line Connect was not tested with and an empty
tool list. It exits 1 when any app fails.

`settings` writes `codex.toml`, `claude_desktop_config.json` and `README.txt`.
Ids come from the bundle name (`Fixture Notes.app` becomes `fixture-notes`).
Pass `id=path` to choose one. Paths with spaces are fine.

- **Codex.** Add the tables to `~/.codex/config.toml`. Each sets
  `startup_timeout_sec = 30` because app binaries start slower than scripts.
- **Claude Desktop.** Add each `mcpServers` entry to
  `~/Library/Application Support/Claude/claude_desktop_config.json`, then quit
  with Cmd+Q and reopen. Server stderr goes to
  `~/Library/Logs/Claude/mcp-server-<id>.log`.

## One app to two apps

`two-apps.ts` writes settings for the first app, then for both, and records the
diff, the doctor reports and a real Codex run that calls one tool per app.

```sh
node --experimental-strip-types examples/clients/two-apps.ts ./evidence First.app Second.app
```

With no apps it uses protocol fixtures. [evidence-fixture](evidence-fixture/)
is such a run: fixture servers, real Codex 0.172.0 loading the generated file
unchanged in a throwaway offline home. The [client diff](evidence-fixture/client-diff.patch)
only appends lines. Fixture results prove the settings and the client wiring.
They do not prove a real Ergon app.

| Client | Status |
|---|---|
| Codex 0.172.0 (app-server, no model) | tested with fixtures, two apps |
| Claude Desktop 19.39161.1 | untested, see below |
| Claude Code | see below |

### Claude Desktop needs a manual run

There is no safe isolated run yet. Launching a second Claude Desktop with
`CLAUDE_USER_DATA_DIR` set, while the main one was open, still opened the
default profile folder (`LOCK: Access denied` on its IndexedDB) and never
started the configured server before sign-in. Do not repeat that. To test by
hand, quit Claude Desktop, back up its config, add the generated entry, reopen,
check Settings > Developer and `~/Library/Logs/Claude/mcp-server-<id>.log`,
call one read tool, then restore the backup.

# Codex and Claude Code with a local npm install

Run the read-only MCP adapter from a trusted copy of the Ergon Connect package.
The [AI client guide](../../clients.md) covers the API and MCP protocol.

## Generate both files

Start in `Connect/` with the [development dependencies](../../README.md#check-changes)
installed, Node 22.23 or 24.19, npm and Bun. The package check builds the archive
locally. No registry account or Ergon service is required.

```sh
bun run package:check
node --experimental-strip-types --test examples/clients/config.test.ts
project="$(mktemp -d)"
archive="$PWD/build/ergon-connect-0.1.0-alpha.1.tgz"
(
  cd "$project" || exit 1
  printf '%s\n' '{"private":true}' > package.json
  npm install --offline --ignore-scripts --no-audit --no-fund "$archive"
)
node --experimental-strip-types examples/clients/config.ts "$project" "$project/settings"
```

The test installs a separate copy offline, discovers only `books-searchBooks`
and calls it over stdio against a temporary Books provider. It requires loopback
access and runs without an AI client or model.

The generator checks the package name and CLI entry. Verify package provenance
separately. It writes two files in a **new** directory, leaves client settings
untouched and never reads the credential. Both files pin the current Node and
installed CLI paths and `http://127.0.0.1:4783`. Supply another port as the last
argument if needed. For continued use, install in a stable, trusted directory
and regenerate after moving Node or the package.

## Try one client

In the same shell, [start the gateway and Books](../../README.md#run-separate-processes).
Keep them running. Check the reader grant first.

```sh
ERGON_URL=http://127.0.0.1:4783 ERGON_CLIENT_TOKEN="$reader_key" \
  "$project/node_modules/.bin/ergon-connect" doctor
```

Expect one app and one tool. Review the generated commands before enabling them.
Pass only the temporary reader credential to a trusted client. Keep it out of
prompts, config files and logs.

- **[Codex](https://developers.openai.com/codex/mcp/)**. Merge the stanza from
  `$project/settings/codex.toml` into the intended Codex `config.toml`. Start
  `ERGON_CLIENT_TOKEN="$reader_key" codex` and inspect `/mcp`.
- **[Claude Code](https://code.claude.com/docs/en/mcp)**. Merge the `ergon`
  entry from `$project/settings/.mcp.json` into the trusted project's
  `.mcp.json`. Preserve the literal `${ERGON_CLIENT_TOKEN}` placeholder.
  Run `ERGON_CLIENT_TOKEN="$reader_key" claude` there, review the project
  server approval and inspect `/mcp`.

A connected status checks initialization. To verify a read in an authorized
session, ask the client to call `books-searchBooks` with `{"query":"Swift"}`.
Expect `Swift by Example`. A model session may use the client's own account
and send tool data to its service. Use synthetic data only.

Remove the temporary entries before removing the installation. Stop both
processes and unset the keys as shown in the gateway guide.
