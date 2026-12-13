# Prepare a ChatGPT plugin draft for your Books app

Package one app-owned, read-only operation for review. The app publisher supplies the public domain and OAuth client. No Ergon account is needed. The offline example uses a fictional publisher and reserved `.test` hosts. It cannot connect to ChatGPT.

## Build and inspect

From `Connect`, run Node 22.23 or 24.19. The generator uses only Node built-ins. Tests and inspection also require `unzip`.

```sh
node --experimental-strip-types examples/chatgpt/build.ts examples/chatgpt/example.json ./rowan-books.zip
unzip -t ./rowan-books.zip
unzip -p ./rowan-books.zip plugin.json
unzip -p ./rowan-books.zip mcp.json
node --experimental-strip-types --test examples/chatgpt/build.test.ts
```

Choose a new output filename on each run. Keep ZIP files out of version control. The two root files use the [portable Agent Plugins format](https://developers.openai.com/plugins/build/plugins). The package contains listing metadata, five proposed positive cases, three negative cases and an OAuth connection for one Streamable HTTP server. It contains no server implementation. The generator makes no network requests, checks no domain ownership and uploads nothing.

**Compatibility note.** This draft follows the [OpenAI submission example](https://developers.openai.com/plugins/deploy/submission) for OAuth settings in the server's `extensions` object. The [portable MCP 1.0.0 schema](https://agent-plugins.org/schemas/1.0.0/mcp.schema.json) currently rejects this additional field. The tests verify archive integrity and the OpenAI-specific fields. Check the current dashboard validator before submission.

## Configure your own app

Copy [example.json](example.json) outside the repo. Replace the example values with public information before generating your draft.

- Choose your own stable plugin name, display name, verified publisher name and four HTTPS listing URLs. Adapt the listing copy, test cases and version in [build.ts](build.ts) to the real app.
- Set `resource` to the canonical `https://<your-host>/mcp` URL. This narrow example accepts simple DNS names and HTTPS paths without ports, credentials, query strings or fragments.
- Use a registered OAuth client in `provided` mode. Put only its public identifier in `clientId`. Never include tokens, secrets, private keys or reviewer logins in these files. Give every public value a manual review.
- Copy only the five fields shown in `authorizationServer` from the app owner's trusted authorization server metadata. Confirm the issuer matches the resource server configuration. The generator checks for declared `S256` and `books:read` support. Only the authorization URL, token URL and client information go into the OAuth settings. The actual authorization server must enforce PKCE and issue audience-bound tokens.

## Before public review

1. Host an app-specific HTTPS MCP server and publish [OAuth protected resource metadata](https://developers.openai.com/plugins/build/auth). Validate the issuer, token audience, expiry, user and scope on every protected call. Bind each user to their own collection. Keep the loopback Connect gateway private.
2. Expose only `books-searchBooks` with one required string `query` and the first matching title. Advertise OAuth scope `books:read`. For this bounded catalog, set `readOnlyHint` to true and both `destructiveHint` and `openWorldHint` to false. Verify the annotations match the actual service. Follow the [plugin guidelines](https://developers.openai.com/plugins/plugin-guidelines) on third-party rights and individually reviewed tools. Keep generic dispatch, unrestricted discovery and bookmark writes out of this plugin.
3. Test the hosted integration in an eligible ChatGPT workspace. A local ZIP check does not establish tool availability in ChatGPT or on mobile.
4. Follow the [submission workflow](https://developers.openai.com/plugins/deploy/submission) and [remote MCP review requirements](https://developers.openai.com/plugins/deploy/app-review). Verify publisher identity and domain, register the dashboard callback URL, complete OAuth setup and inspect the tool scan. Supply a primary icon and reviewer-accessible walkthrough. Enter any required client secret and dedicated test-account credentials only in their designated dashboard fields.
5. Run all eight cases with the test account. Replace fixture expectations with verified results for the actual application. Confirm each negative case makes no tool call. Review privacy, terms, availability and rights before deciding whether to submit. This kit makes no approval or publication claim.
