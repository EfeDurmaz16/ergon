import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { test, type TestContext } from "node:test"
import { setTimeout as delay } from "node:timers/promises"
import { bookTools } from "../src/books.ts"
import { demoConfig, startGateway } from "../src/gateway.ts"
import { createProtectedMCP, type ProtectedMCPConfig } from "../src/oauth.ts"
import { ErgonProvider } from "../src/sdk.ts"

const secret = () => randomBytes(32).toString("hex")
const config = {
  resource: "https://books.example.test/mcp", issuer: "https://login.example.test",
  introspectionURL: "https://login.example.test/check",
  clientId: "books-client", introspectionClientId: "service", introspectionSecret: secret(),
  scope: "books:read", app: { appId: "books", tools: [bookTools[0]] },
  bindings: [{ subject: "a", url: "http://127.0.0.1:1", token: secret() }],
}
const valid = {
  active: true, token_use: "access", token_type: "Bearer", sub: "a", iss: config.issuer, aud: config.resource,
  client_id: config.clientId, scope: config.scope, exp: Math.floor(Date.now() / 1000) + 3600,
}
const list = { jsonrpc: "2.0", id: 1, method: "tools/list" }
const call = { ...list, method: "tools/call", params: { name: "books-searchBooks", arguments: { query: "Swift" } } }
function request(token = "", body: object = list) {
  return new Request(config.resource, { method: "POST", body: JSON.stringify(body), headers: {
    "Content-Type": "application/json", "MCP-Protocol-Version": "2025-11-25",
    ...(token && { Authorization: "Bearer " + token }),
  } })
}

function mockIssuer(t: TestContext, respond: (token: string) => Response) {
  const real = globalThis.fetch
  const seen: string[] = []
  t.mock.method(globalThis, "fetch", async (...args: Parameters<typeof fetch>) => {
    const [url, init] = args
    if (url !== config.introspectionURL) return real(...args)
    const req = new Request(url, init)
    assert.equal(req.redirect, "error")
    assert.equal(req.headers.get("authorization"), "Basic " + Buffer.from("service:" + config.introspectionSecret).toString("base64"))
    const token = new URLSearchParams(await req.text()).get("token")!
    seen.push(token)
    return respond(token)
  })
  return seen
}

test("pin the issuer, read policy and distinct subject destinations at startup", () => {
  const first = config.bindings[0]
  for (const change of [
    { issuer: "http://insecure.test" }, { resource: config.resource + "?access_token=x" },
    { scope: "two scopes" }, { app: { ...config.app, tools: bookTools } }, { bindings: [] },
    { bindings: [first, { ...first, token: secret(), subject: "b" }] },
    { bindings: [first, { ...first, url: "http://127.0.0.1:2", subject: "b" }] },
    { bindings: [first, { ...first, url: "http://127.0.0.1:2", token: secret() }] },
  ]) assert.throws(() => createProtectedMCP({ ...config, ...change }))
})

test("public metadata, bearer challenge and fail-closed introspection", async t => {
  const handle = createProtectedMCP(config)
  const path = "https://books.example.test/.well-known/oauth-protected-resource"
  for (const url of [path, path + "/mcp"]) {
    const metadata = await handle(new Request(url))
    assert.deepEqual(await metadata.json(), { resource: config.resource, authorization_servers: [config.issuer],
      scopes_supported: [config.scope], bearer_methods_supported: ["header"] })
  }
  let reply = Response.json(valid)
  const seen = mockIssuer(t, () => reply)
  const challenge = await handle(request())
  assert.equal(challenge.status, 401)
  assert.ok(challenge.headers.get("www-authenticate")?.includes(path + "/mcp"))
  assert.doesNotMatch(challenge.headers.get("www-authenticate")!, /error=/)
  const browser = request("secret")
  browser.headers.set("origin", config.issuer)
  assert.equal((await handle(browser)).status, 403)
  assert.deepEqual(seen, [])
  for (const change of [
    { active: false }, { token_use: "refresh" }, { token_use: undefined }, { token_type: "DPoP" },
    { iss: "another" }, { aud: [config.resource, "another"] }, { aud: "another" }, { client_id: "another" },
    { exp: 1 }, { exp: undefined }, { nbf: valid.exp }, { cnf: {} },
  ]) {
    reply = Response.json({ ...valid, ...change })
    assert.equal((await handle(request("secret"))).status, 401)
  }
  for (const change of [{ scope: "books:reader" }, { sub: "another" }]) {
    reply = Response.json({ ...valid, ...change })
    assert.equal((await handle(request("secret"))).status, 403)
  }
  for (reply of [new Response("secret", { status: 503 }), Response.json({ oversized: "x".repeat(65536) })]) {
    const result = await handle(request("secret"))
    assert.equal(result.status, 503)
    assert.deepEqual(await result.json(), { error: "authorization_unavailable" })
  }
})

test("two issuances use separate live gateways and revocation applies on the next request", async t => {
  const bindings: ProtectedMCPConfig["bindings"] = []
  const providers = []
  for (const subject of ["a", "b"]) {
    const token = secret(), owner = secret()
    const gateway = await startGateway(demoConfig(secret(), owner, token))
    t.after(() => gateway.close())
    bindings.push({ subject, token, url: gateway.url })
    const provider = new ErgonProvider({ url: gateway.url, token: owner, appId: "books", tools: bookTools,
      async run() { return "private " + subject } })
    await provider.register()
    providers.push(provider)
  }
  let active = true
  const seen = mockIssuer(t, sub => Response.json({ ...valid, sub, active, aud: [config.resource] }))
  const handle = createProtectedMCP({ ...config, bindings })
  const catalog = await (await handle(request("a"))).json()
  const tools = catalog.result.tools
  assert.deepEqual(tools.map((tool: { name: string }) => tool.name), [call.params.name])
  assert.deepEqual(tools[0].securitySchemes, [{ type: "oauth2", scopes: [config.scope] }])
  assert.deepEqual(tools[0]._meta.securitySchemes, tools[0].securitySchemes)
  assert.deepEqual(tools[0].annotations, { readOnlyHint: true, destructiveHint: false, openWorldHint: false })
  const write = await handle(request("a", { ...call, params: { name: "books-bookmarkBook" } }))
  assert.equal((await write.json()).error.code, -32602)
  await Promise.all(providers.map(async (provider, i) => {
    const sub = bindings[i].subject
    const response = handle(request(sub, call))
    for (let attempt = 0; attempt < 100 && !await provider.poll(); attempt++) await delay(20)
    assert.deepEqual((await (await response).json()).result.structuredContent, { value: "private " + sub })
  }))
  active = false
  assert.equal((await handle(request("a", call))).status, 401)
  assert.equal(await providers[0].poll(), false)
  assert.deepEqual(seen, ["a", "a", "a", "b", "a"])
})

test("expiry during discovery prevents dispatch even after a positive introspection", async t => {
  const handle = createProtectedMCP(config)
  let expired = false
  t.mock.method(Date, "now", () => (valid.exp - (expired ? 0 : 60)) * 1000)
  const paths: string[] = []
  t.mock.method(globalThis, "fetch", async (url: string, init: RequestInit) => {
    paths.push(url)
    if (url === config.introspectionURL) return Response.json(valid)
    assert.equal(init.headers && new Headers(init.headers).get("Authorization"), "Bearer " + config.bindings[0].token)
    expired = true
    return Response.json({ apps: [config.app] })
  })
  const result = await (await handle(request("a", call))).json()
  assert.equal(result.result.isError, true)
  assert.equal(expired, true)
  assert.deepEqual(paths, [config.introspectionURL, config.bindings[0].url + "/v1/apps"])
})
