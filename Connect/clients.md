# Build an AI client

Start with the [one-command demo](README.md). For a custom assistant, the smallest working client is [examples/web/demo.ts](examples/web/demo.ts). A model can propose a tool and arguments. Keep credentials and the final dispatch decision in your own trusted code.

## Discover and call

Run this in a trusted TypeScript host with a configured origin and a reader token. Substitute your product's reviewed schema and input limits when adding tools.

```ts
import { ErgonClient } from "./src/sdk.ts"

const client = new ErgonClient({ url, token })
const apps = await client.connectedApps()
const books = apps.find(app => app.appId === "books")
const search = books?.tools.find(tool => tool.name === "searchBooks")
if (!search || search.effect !== "read" ||
    search.inputSchema.required.length !== 1 ||
    search.inputSchema.properties.query?.type !== "string") {
  throw new Error("No compatible book search")
}
const title = await client.call("books.searchBooks", { query: "Swift" }, true)
```

The final `true` requires a read at dispatch. Use `listTools()` for a flat list with app IDs. Pin names, descriptions and allowed argument shapes before passing tools to a model. Treat every returned string as data. Keep an explicit budget for tool calls. [Apple's local model example](examples/assistant/README.md) checks an actual execution receipt.

For an approval-capable client use a distinct grant and the provider's approval UI. The client sends `client.call("books.bookmarkBook", { title })`. It cannot supply the decision. On denial, stop. If the response is lost, reconcile with Books before any new attempt. When Books is offline, ask the user to open it. [Lifecycle and failure modes](protocol.md).

## MCP

For a local package install, [generate Codex or Claude Code settings](examples/clients/README.md). Expose a reader credential only. Run a cooperating provider and the gateway as in [the setup guide](README.md). The stdio bridge starts with `node --experimental-strip-types /absolute/path/to/Connect/src/stdio.ts` and reads `ERGON_URL` and `ERGON_CLIENT_TOKEN` from its environment. The HTTP endpoint is `http://127.0.0.1:4783/mcp` for clients running on the same host.

- The adapter maps `books.searchBooks` to `books-searchBooks`. The hyphen separates the two identifiers. Discover with `tools/list` and invoke with `tools/call`. Successful reads return text and `structuredContent.value`. Approval tools stay private.
- Supported subsets are [2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) and [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http). Legacy stdio uses initialization. Modern requests use inline metadata and matching HTTP headers. There is one page of tools. No subscriptions or streamed responses. See [protocol examples](tests/mcp.test.ts).

### Codex

Use the [disposable check](README.md) for the Swift host. For any running Books provider, these commands use the temporary reader credential from the gateway setup. They create a temporary Codex home and verify discovery, successful output and malformed inputs.

```sh
ERGON_CLIENT_TOKEN="$reader_key" python3 ../Examples/CotEditor/check_codex.py --connect http
ERGON_CLIENT_TOKEN="$reader_key" python3 ../Examples/CotEditor/check_codex.py --connect stdio
```

For a manually configured client, supply a dedicated reader credential via `ERGON_CLIENT_TOKEN` in that client's environment. Example [Codex configuration](https://developers.openai.com/codex/mcp/).

```toml
[mcp_servers.ergon]
url = "http://127.0.0.1:4783/mcp"
bearer_token_env_var = "ERGON_CLIENT_TOKEN"
```

### Claude Code

In a trusted development project, add a local stdio entry using [Claude Code's MCP configuration](https://code.claude.com/docs/en/mcp). The example keeps the credential out of the configuration. Set the reader credential in the client environment.

```json
{
  "mcpServers": {
    "ergon": {
      "type": "stdio",
      "command": "/absolute/path/to/node",
      "args": ["--experimental-strip-types", "/absolute/path/to/Connect/src/stdio.ts"],
      "env": { "ERGON_CLIENT_TOKEN": "${ERGON_CLIENT_TOKEN}" }
    }
  }
}
```

Use `claude mcp get ergon` to check connectivity. A successful initialization alone does not verify the tool call. Confirm that a query for Swift returns the expected book before relying on the integration.

### ChatGPT

A phone with ChatGPT installed cannot automatically discover these demo apps. An iOS App Intent makes an action available to the system. Cross-app dispatch requires a supported path. See [Apple's explanation](https://developer.apple.com/videos/play/wwdc2026/8011/?time=498).

[Custom ChatGPT MCP connections](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) currently target the web. For an eligible workspace, a separate hosted service would need to expose the reviewed reads through a supported HTTPS endpoint or secure tunnel. Map each authenticated user to their own grants and enforce access on every call. A published [ChatGPT plugin](https://developers.openai.com/plugins/deploy/submission) requires its own integration and review. [Availability varies by surface](https://help.openai.com/en/articles/20001256-plugins-in-chatgpt).

Try the [publisher-owned HTTPS and OAuth reference](examples/self-host/README.md) and [draft ZIP generator](examples/chatgpt/README.md). You supply the authorization server and hosting. The ZIP uses example domains. There is no published plugin or mobile ChatGPT validation. Do not paste a local reader token into ChatGPT. Codex's local MCP connection does not register an app with ChatGPT.
