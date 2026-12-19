# Ergon Connect

Let an assistant ask a cooperating app to do something. The app owns the data, the operator grants access to named tools, and the app's user decides each proposed write. This experimental kit runs separately from the Swift package.

## Verify one function

With Node 22.23 or 24.19 and Codex CLI installed, run the following from `Connect`. Choose a new directory.

```sh
mkdir -p build
node --experimental-strip-types src/cli.ts init ./build/words --verify
```

Codex discovers a local read and checks its integer result. No model turn or account is needed. [Create a Swift host, adapt a JavaScript function and measure calls](first-call.md). [Inspect source](inspect.md) without running the project or [return typed values](typed.md). The [ten application trials](examples/trials/results.md) cover both native components and command-line tools.

## Try the complete flow

From this directory, use Node 22.23 or 24.19. There are no runtime dependencies. The demo creates temporary credentials and a loopback server, discovers Books, searches for Swift, denies one bookmark, approves a fresh request and revokes the assistant. It checks the resulting in-memory state. Decisions are scripted.

```sh
node --experimental-strip-types src/demo.ts
```

To try an actual consumer on macOS 26+, build [ErgonShelf](../docs/shelf.md) and choose a check. Each command starts its own gateway, gives the client only a reader grant and invokes the compiled Swift app. No persistent MCP settings are needed.

```sh
swift build --package-path .. --product ErgonShelf
node --experimental-strip-types examples/check-client.ts codex
node --experimental-strip-types examples/check-client.ts apple
```

The Codex check requires the Codex CLI (tested with 0.172.0) and Python 3.9+. It calls tools directly over stdio and HTTP without inference. The Apple check uses a ready on-device model and verifies a successful read receipt. Both should return `Swift by Example`.

## Local playground and SDK

Use Node 22.23 or 24.19, npm, Bun and unzip. Run these commands from `Connect`.

```sh
bun install --frozen-lockfile --ignore-scripts
bun run playground
```

Open the printed loopback URL. Search for `trees` and expect `A Guide to Urban Trees`. Inspect the request, response, timing and counters. The portal uses an isolated Books provider and a single read grant. Its counters reset on restart. It never asks for a credential or exports telemetry. Stop with Ctrl+C.

For the SDK alone, run `bun run package:check`. It builds an ESM archive and declarations, installs the archive into a temporary project offline, compiles a consumer and checks real reads and CLI commands. Compare the local SHA-256 with the downloaded bytes. This detects accidental changes, not publisher identity.

```sh
(cd build && shasum -a 256 -c ergon-connect-0.1.0-alpha.1.tgz.sha256)
archive="$PWD/build/ergon-connect-0.1.0-alpha.1.tgz"
# In a new development project
mkdir -p ./build/consumer && cd ./build/consumer
npm init -y
npm install --offline --ignore-scripts "$archive"
npx --offline --no ergon-connect doctor
npx --offline --no ergon-connect demo
```

This [private alpha](packaging/README.md) is distributed as a local archive. Pin the exact version and digest. Review permissions and regenerate client settings on upgrades. The project does not publish to npm or require an Ergon account.

## Choose your role

| Start here | What runs |
| --- | --- |
| [AI app developer](clients.md) | Discover allowed tools, call a read, handle failure, connect MCP clients |
| [Codex and Claude Code](examples/clients/README.md) | Generate local stdio settings without storing credentials |
| [ChatGPT](examples/chatgpt/README.md) | Generate a publisher-branded draft ZIP for review |
| [Self-hosted MCP](examples/self-host/README.md) | Connect the publisher's OAuth server to a reviewed read |
| [Independent pilot](examples/adoption/README.md) | Measure activation, repeat use and deployment friction locally |
| [App developer](#offer-an-action) | Register tools and decide which calls reach the app |
| [React Native](examples/react-native/README.md) | Two separately installed iOS apps with native confirmation |
| [Flutter and Dart](examples/flutter/README.md) | Swift method channel, Books host and Dart client |
| [Electron](examples/electron/README.md) | Native confirmation in a trusted main process |
| [Tauri](examples/tauri/README.md) | Rust provider and a narrow IPC command |
| [Web backend](examples/web/README.md) | Expose one reviewed OpenAPI operation from a local HTTP service |
| [Swift](examples/swift/README.md) | Adapt the compiled Swift Shelf executable |
| [Apple model](examples/assistant/README.md) | Validate a discovered tool, then call it with a local model |

## Who owns access?

Keep app IDs, tool names, effects, schemas and required scopes in reviewed code. The app and its authorization server own live consent, revocation and data access. Inject operational secrets separately. No Ergon account, hosted catalog or central token store is involved.

A local client can run the installed CLI. A remote client needs a reachable service. The publisher can operate its own HTTPS endpoint under its own brand. The [self-hosted example](examples/self-host/README.md) requires a compatible issuer and isolated gateways. It is a reference for testing, with no public deployment, managed service or production assurance.

## Run separate processes

Use a trusted development machine and synthetic data. Generate three separate random values. Keep them in shell variables in one terminal. Never commit them or send them in a prompt. The sample below gives each child only its role's credentials. Stop the demo before starting another gateway on this port.

```sh
provider_key="$(openssl rand -hex 32)"
assistant_key="$(openssl rand -hex 32)"
reader_key="$(openssl rand -hex 32)"
ERGON_PROVIDER_TOKEN="$provider_key" ERGON_CLIENT_TOKEN="$assistant_key" ERGON_READER_TOKEN="$reader_key" \
  node --experimental-strip-types src/main.ts &
gateway_pid=$!
```

Wait for the listening message. Start one Books provider. To try a platform example, replace this command with the provider in its guide.

```sh
ERGON_PROVIDER_TOKEN="$provider_key" node --experimental-strip-types src/books-host.ts &
books_pid=$!
```

After Books reports ready, try the client. Then stop just these two processes.

```sh
ERGON_CLIENT_TOKEN="$reader_key" node --experimental-strip-types examples/web/demo.ts client Swift
kill "$books_pid" "$gateway_pid"
unset provider_key assistant_key reader_key
```

The default origin is `http://127.0.0.1:4783`. Set `ERGON_PORT` on the gateway and `ERGON_URL` on peers for a different port. The CLI's demo policy grants Books two operations, assistant both operations and optional reader only search. A provider may register a subset. Only one session per app is active. To add your own apps, pass a reviewed [policy](src/broker.ts) to [startGateway](src/gateway.ts). Use distinct credentials and an explicit list of fully qualified names for each client. [Two-provider test](tests/gateway.test.ts).

## Offer an action

The TypeScript SDK lives in [src/sdk.ts](src/sdk.ts). Use these sources directly in a trusted host. Here the app supplies `url`, `token` and a local confirmation UI called `confirmBookmark`.

```ts
import { ErgonProvider } from "./src/sdk.ts"
import { bookTools, createBooks, titles } from "./src/books.ts"

const books = createBooks()
const provider = new ErgonProvider({
  appId: "books", tools: bookTools, url, token, run: books.run,
  async approve(caller, name, args) {
    if (caller !== "assistant" || name !== "bookmarkBook") return false
    if (typeof args.title !== "string" || !titles.includes(args.title)) return false
    return confirmBookmark(caller, args.title)
  },
})
await provider.register()
await provider.poll()
```

Poll serially about every 250 ms while active. [Example loop](src/books-host.ts). Show the caller and resolved arguments. Deny on dismissal and recheck foreground state and local permissions before the handler mutates anything. Approval is mandatory for writes. Reads can also disclose sensitive content. Authorize each read before returning a value.

## Check changes

```sh
bun install --frozen-lockfile --ignore-scripts
bun run verify
node --experimental-strip-types --test examples/swift/provider.test.ts
```

The last check requires the Swift build above. Each platform guide lists its own prerequisites. The test fixtures use temporary ports and synthetic books. See the [protocol and limits](protocol.md) before adapting the examples.
