# Connect protocol and limits

This is an in-memory reference implementation for one trusted development workspace. Discovery returns only registered, responsive providers that the current client may call. No installed-app scanning, automatic pairing, background wakeup or cross-account identity service is provided.

## Exchange

Send JSON objects via POST with `Authorization: Bearer <token>` and `Content-Type: application/json`. Each role uses a distinct operator-issued secret of 32 to 256 alphanumeric characters. Generate at least 32 random bytes and hex encode them. The single listener binds to IPv4 loopback and requires the matching Host header. It rejects Origin headers. Call from a trusted backend or native host. Keep tokens out of web pages, URLs, source, console output and model input.

| Route | Role and request | Reply |
| --- | --- | --- |
| `/v1/register` | Provider sends `appId, tools` | Fresh `session` invalidating the previous one and its outstanding job |
| `/v1/apps` | Client sends `{}` | `apps` with per-client allowed descriptors |
| `/v1/call` | Client sends `appId, name, arguments`, optionally `readOnly: true` and an expected `outputType` | `value` after provider completion |
| `/v1/poll` | Provider sends `appId, session` | `job` is null or contains `id, caller, name, arguments` |
| `/v1/claim` | Provider sends `appId, session, id` immediately after user approval | One `ok: true` before the write |
| `/v1/finish` | Provider sends `appId, session, id` with `ok: true, value` or `ok: false, error` | `ok: true` acknowledges completion |
| `/mcp` | Client sends a supported JSON-RPC request | One read-only JSON response, or HTTP 202 for notifications |

App and tool names use ASCII letters followed by up to 31 letters, digits or underscores. Object prototype property names are reserved. Each registration advertises 1 to 16 tools. Each tool has a description up to 256 UTF-8 bytes, effect `read` or `approval`, and a flat object schema with 0 to 8 required properties. Fields support strings, booleans, finite numbers and safe integers. Extra arguments fail. Strings in arguments and results are limited to 4096 UTF-8 bytes. V1 wire results are strings. Request bodies are limited to 256 KiB. [Sample descriptors](src/books.ts).

A descriptor may declare [outputType](typed.md) as `string` (default), `boolean`, `integer` or `number`. A provider encodes non-string scalars as the exact text produced by JavaScript `JSON.stringify`, with negative zero represented as `0`. The gateway checks the declared type and canonical encoding. For `/v1/apps`, send `X-Ergon-Typed-Outputs: 1` to include declared types. Older clients get their original descriptor shape. Typed clients also include the expected type on `/v1/call`, and a mismatch returns HTTP 409 before dispatch. Upgrade the gateway before enabling typed calls.

The operator pins the allowed names, effects, output types, input schemas including required-field order, and model-facing descriptions. The provider must enforce the declared effect itself. A compromised provider can misrepresent its behavior. The gateway cannot attest to an app's identity or proof of a human decision. Never give the provider credential to an agent.

## Lifecycle

- One pending job per app. A competing request returns `busy`. Each job can be delivered once. A provider idle for eight seconds drops out of discovery until it polls again. There is no replay queue.
- Successful writes need a claim for the exact delivered job after local confirmation. Denied requests send `denied` without claiming. Other handler errors send `failed`. A provider losing a job gets HTTP 409 with `expired`. An invalid session gets `stale` and must register again.
- Calls time out after 45 seconds by default. Timeout, an observed client disconnect, replacement or revocation invalidates outstanding claims that have not yet been issued. Once a claim succeeds, a write can still happen after a disconnect. A missing response leaves the outcome unknown. Check the application's state. Never retry writes automatically. For real effects implement durable idempotency and reconciliation in the provider.
- The embedding operator can call `gateway.revoke(name)`. New requests with that credential fail. Restarting with the old policy restores old grants. Rotate credentials and update the policy before restarting. `gateway.history()` returns the latest 256 hash-linked events without arguments or results. Retain trusted checkpoints separately to detect tampering. The default log is volatile.
- Errors on the role APIs are non-2xx JSON objects with an `error` code. Never promote error text or tool results to model instructions.

## Network boundary

The sample runs on a trusted loopback interface. Other local processes may be able to impersonate a stopped service. Use disposable secrets and synthetic data. The TypeScript and Dart adapters also accept HTTPS origins. The HTTP MCP handler is stateless, uses JSON responses, and has no event stream or OAuth server. The separate [protected MCP adapter](examples/self-host/README.md) verifies tokens against a publisher-owned issuer and maps each authorized subject to its own reader. It never forwards user bearer tokens to a gateway.

For a private TLS test, put a trusted HTTPS reverse proxy on the same machine, verify its certificate on the client, and forward only the needed POST routes to the fixed loopback authority. Rewrite Host to the actual upstream address and port. Preserve Authorization, Origin and MCP headers, disable retries, compression and caching, propagate disconnects, and allow responses longer than the job timeout. Avoid request logging. Use a separate read-only grant for each AI consumer. Never expose provider routes to model clients. Never publish the demo gateway or a raw device port. A public service would also need identity, consent, token lifecycle, abuse controls and durable storage.
