# Ergon Connect

An experimental ESM library for connecting an assistant to a cooperating app.
Use Node 22.23 or 24.19 on a trusted development machine. This private alpha
installs from the local tarball. It has no runtime dependencies.

```sh
npm install --offline --ignore-scripts /absolute/path/to/ergon-connect-0.1.0-alpha.1.tgz
```

Use the reader credential issued by the operator. Keep it in a trusted client
process and out of model inputs. This example assumes the Books provider is
online at the configured gateway.

```js
import { ErgonClient } from "ergon-connect"

const client = new ErgonClient({
  url: "http://127.0.0.1:4783",
  token: process.env.ERGON_CLIENT_TOKEN,
})
const tools = await client.listTools()
if (tools.some(t => t.appId === "books" && t.name === "searchBooks" && t.effect === "read")) {
  console.log(await client.call("books.searchBooks", { query: "Swift" }, true))
}
```

The root exports the client and provider. Use `ergon-connect/gateway` for the
in-memory Node gateway, `ergon-connect/mcp` for the read-only adapter and
`ergon-connect/books` for synthetic examples. Use separate credentials for
each participant. The host must independently approve writes. If a response
is lost, verify application state before trying again.

The Node-only `ergon-connect/oauth` export provides `createProtectedMCP` for
closed catalogs of reviewed reads. Supply your own authorization server,
isolated per-user gateways, TLS proxy and rate limits. See the repository's
`Connect/examples/self-host` guide before using it.

## CLI

After local installation run these commands in your project. The demo uses
temporary credentials, a loopback gateway and scripted decisions. Doctor
checks the runtime and skips discovery unless you configure the gateway.

```sh
npx --offline --no ergon-connect --version
npx --offline --no ergon-connect doctor
npx --offline --no ergon-connect demo
```

Pass both `ERGON_URL` and `ERGON_CLIENT_TOKEN` in the environment for a live
discovery check. Use the installed `ergon-connect mcp` with a dedicated
reader token as a local stdio server. Keep credentials out of CLI arguments.
