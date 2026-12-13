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
