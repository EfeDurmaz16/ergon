# Host the Books MCP resource

Run the [Rowan Books draft](../chatgpt/example.json) under the app publisher's domain and identity provider. The app owns its users, consent, infrastructure and logs. The only public operation is `books-searchBooks` with scope `books:read`. No Ergon account or hosted service is involved.

## Run from Connect

Use Node 22.23 or 24.19. The first command uses synthetic fixtures and needs only loopback access. The second requires private configuration.

```sh
node --experimental-strip-types --test examples/self-host/server.test.ts
node --experimental-strip-types examples/self-host/server.ts
```

Inject `ERGON_OAUTH_CONFIG` as one JSON string into the server process. This template intentionally fails until the placeholders are replaced. Change the reserved domains and public client ID to match the publisher's registration.

```json
{
  "resource": "https://books.example.test/mcp",
  "issuer": "https://login.example.test",
  "clientId": "rowan-books-public-client",
  "introspectionURL": "https://login.example.test/introspect",
  "introspectionClientId": "rowan-resource-server",
  "introspectionSecret": "",
  "bindings": [
    { "subject": "replace-with-exact-sub", "url": "http://127.0.0.1:4783", "token": "" }
  ]
}
```

1. Provision **one isolated gateway and Books data store per subject**. Give each binding a distinct gateway origin and a separate random alphanumeric reader token of 32 to 256 characters allowing only `books.searchBooks`. For a local fixture run `src/main.ts` with distinct `ERGON_CLIENT_TOKEN`, `ERGON_PROVIDER_TOKEN` and `ERGON_READER_TOKEN`. Run `src/books-host.ts` separately with only its provider token and `ERGON_URL`. Use the reader token in the binding. The demo catalog contains the same two public titles for everyone. Separate URLs alone cannot ensure data isolation.
2. Configure your authorization server to issue audience-bound access tokens and enforce consent and PKCE. The resource server sends each bearer token to the pinned HTTPS introspection URL with its own HTTP Basic credentials. A positive JSON reply needs `active: true`, `token_type: Bearer`, `token_use: access`, exact `iss`, `sub`, `client_id`, a sole `aud` matching the resource, `scope` including `books:read` and future `exp` in epoch seconds. If present, `nbf` must have passed. Sender-constrained tokens are unsupported.
3. Keep credentials out of arguments, source files and logs. An operator can use a secret manager such as Vault KV to inject the introspection secret and reader grants. Rotate grants and restart on binding changes. The host never persists user access or refresh tokens. Only the selected reader credential reaches the gateway.

The adapter is for a closed catalog with read-only operations. Discovery returns the reviewed manifest even if the provider is offline. Each call rechecks the live grant and schema. Access is evaluated per request, with expiry checked again before dispatch. Revoking access does not recall an in-flight result. The mandatory `token_use` field is a provider-specific extension to [RFC 7662](https://www.rfc-editor.org/rfc/rfc7662). Check issuer support before choosing this adapter.

## Proxy contract

Terminate TLS at a trusted proxy on the same isolated host. Restrict incoming SNI and Host to the configured domain. Reject ambiguous paths, query strings, browser origins and duplicate credentials before rewriting. Forward only these literal routes to `127.0.0.1:4784` (override with `ERGON_MCP_PORT`) and set upstream Host to that exact address and port.

- `GET /.well-known/oauth-protected-resource` and `GET /.well-known/oauth-protected-resource/mcp`
- `POST /mcp` with JSON, Authorization and MCP headers preserved

Never publish the gateway port or log request bodies and credentials. Preserve status codes, `WWW-Authenticate` and `Cache-Control`. The host ignores forwarded addresses, rejects Origin and Sec-Fetch-Site, and caps headers at 16 KiB and request bodies at 64 KiB. Set proxy deadlines of 5000 ms for headers and 10000 ms for the whole incoming request. Allow up to 70000 ms for upstream reads. Apply per-client limits at the edge. The example has only a shared budget of 60 requests per minute per process and 32 connections.

With a running host, check discovery and the anonymous challenge locally.

```sh
curl -i http://127.0.0.1:4784/.well-known/oauth-protected-resource/mcp
curl -i -H 'Content-Type: application/json' -d '{}' http://127.0.0.1:4784/mcp
```

Expect 200 with the configured public resource, then 401 with its metadata URL. These checks do not exercise public TLS, OAuth issuance, client compatibility or marketplace review.
