import assert from "node:assert/strict"
import { request, type OutgoingHttpHeaders } from "node:http"
import { test, type TestContext } from "node:test"
import { startHost } from "./server.ts"

const fixture = {
  resource: "https://books.example.test/mcp", issuer: "https://login.example.test",
  clientId: "rowan-books-public-client", introspectionURL: "https://login.example.test/introspect",
  introspectionClientId: "resource", introspectionSecret: "fixture-only",
  bindings: [{ subject: "user", url: "http://127.0.0.1:4783", token: "r".repeat(32) }],
}
const metadata = "/.well-known/oauth-protected-resource"

async function host(t: TestContext) {
  const server = await startHost(fixture)
  t.after(() => server[Symbol.asyncDispose]())
  const address = server.address()
  assert(address && typeof address === "object")
  assert.equal(address.address, "127.0.0.1")
  return async (path: string, headers: OutgoingHttpHeaders = {}, body?: string) => {
    const method = body === undefined ? "GET" : "POST"
    const reply = await new Promise<import("node:http").IncomingMessage>((resolve, reject) => {
      const req = request({ host: address.address, port: address.port, method, path, headers }, resolve)
      req.on("error", reject)
      if (body) req.write(body)
      req.end()
    })
    let text = ""
    for await (const chunk of reply) text += chunk
    return { status: reply.statusCode, headers: reply.headers, text }
  }
}

test("discovery and challenges use the configured origin behind the proxy", async t => {
  const send = await host(t)
  for (const path of [metadata, metadata + "/mcp"]) {
    const response = await send(path, { "X-Forwarded-Host": "other.example.test" })
    assert.equal(response.status, 200)
    assert.equal(response.headers["cache-control"], "no-store")
    assert.deepEqual(JSON.parse(response.text), {
      resource: fixture.resource, authorization_servers: [fixture.issuer],
      scopes_supported: ["books:read"], bearer_methods_supported: ["header"],
    })
  }
  const reply = await send("/mcp", {}, "{}")
  assert.equal(reply.status, 401)
  assert.ok(reply.headers["www-authenticate"]?.includes("https://books.example.test" + metadata + "/mcp"))
})

test("the loopback transport rejects unexpected routes, headers and oversized bodies", async t => {
  const send = await host(t)
  assert.equal((await send("/mcp")).headers.allow, "POST")
  assert.equal((await send(metadata, {}, "{}")).status, 405)
  for (const path of ["/mcp?query", "/a/../mcp", "//mcp", fixture.resource, "/v1/apps"]) {
    assert.equal((await send(path, {}, "{}")).status, 404)
  }
  for (const headers of [{ Host: "books.example.test" }, { Origin: "" }, { "Sec-Fetch-Site": "cross-site" }]) {
    assert.equal((await send(metadata, headers)).status, 403)
  }
  assert.equal((await send("/mcp", { Authorization: ["bad", "duplicate"] }, "{}")).status, 400)
  assert.equal((await send("/mcp", { "Content-Encoding": "gzip" }, "{}")).status, 415)
  assert.equal((await send("/mcp", {}, "a".repeat(65536))).status, 401)
  assert.equal((await send("/mcp", {}, "a".repeat(65537))).status, 413)
})

test("the process bounds its request budget before introspection", async t => {
  const send = await host(t)
  for (let i = 0; i < 60; i++) assert.equal((await send(metadata)).status, 200)
  const reply = await send("/mcp", {}, "{}")
  assert.equal(reply.status, 429)
  assert.ok(Number(reply.headers["retry-after"]) > 0)
})

test("the host fails closed without a complete reader configuration", async () => {
  await assert.rejects(startHost({ ...fixture, bindings: [] }))
  await assert.rejects(startHost({ ...fixture, resource: "http://books.example.test/mcp" }))
  await assert.rejects(startHost({ ...fixture, introspectionSecret: null }))
})
