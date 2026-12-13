# Connect a web backend

Run this from `Connect/` on Node 22.23 or later. The backend hosts a synthetic library on a random loopback port. Its provider publishes one reviewed OpenAPI operation, `GET /search`. A separate client discovers `books.searchBooks` and asks for a title. No model, browser or external service is required.

## Verify locally

The test starts its own gateway, provider and HTTP service with temporary credentials.

```sh
node --experimental-strip-types --test examples/web/web.test.ts
```

For an interactive run, follow the [gateway setup](../../README.md) to provision separate provider and client tokens. Use the same gateway URL in each process. Stop other Books providers first. Run each command in its own terminal.

```sh
# Gateway with both tokens
node --experimental-strip-types src/main.ts

# Backend with ERGON_PROVIDER_TOKEN
node --experimental-strip-types examples/web/demo.ts provider

# AI client with ERGON_CLIENT_TOKEN
node --experimental-strip-types examples/web/demo.ts client Swift
```

Expect `Swift by Example`. Stop the provider and gateway with Ctrl+C. The HTTP service also returns an internal ID. Only the title crosses the gateway. The client requires a read at discovery and again at dispatch.

## Export the service contract

```sh
node --experimental-strip-types examples/web/demo.ts openapi
```

The [reviewed document](books.ts) describes the HTTP service. Its operation ID, summary and query schema supply the tool registration. Hosts choose the origin. The [Swift importer](../../../docs/openapi.md) accepts this document with a host-provided HTTPS base URL and a projection of root field `title` for `/search`. Its HTTPS requirement excludes this HTTP test server.

For a web app, keep tokens on the backend. Authenticate the user and check access before dispatch. Bind each approved read to a fixed origin and path, encode input as query data, reject redirects, bound response sizes and return only reviewed fields. This example trusts its own tiny loopback responses and accepts no external specification or caller-selected URL.
