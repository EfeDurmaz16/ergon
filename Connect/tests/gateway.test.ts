import { strict as assert } from "node:assert"
import { createHash, randomBytes } from "node:crypto"
import { test, type TestContext } from "node:test"
import { setTimeout as sleep } from "node:timers/promises"
import { demoConfig, startGateway } from "../src/gateway.ts"
import { ErgonClient, ErgonProvider } from "../src/sdk.ts"
import { bookTools, createBooks } from "../src/books.ts"

const secret = () => randomBytes(32).toString("hex")
const query = { query: "Swift" }
const title = "Swift by Example"

async function fixture(t: TestContext, timeout = 4000) {
  const caller = secret(), owner = secret(), guest = secret()
  const policy = demoConfig(caller, owner, guest)
  const gateway = await startGateway(policy, 0, timeout)
  t.after(() => gateway.close())
  const { url } = gateway
  const client = new ErgonClient({ url, token: caller })
  const reader = new ErgonClient({ url, token: guest })
  const books = createBooks()
  const config = { url, token: owner, tools: bookTools, appId: "books", run: books.run }
  function post(token: string, path: string, body: object, headers: Record<string, string> = {}, signal?: AbortSignal) {
    return fetch(url + path, {
      method: "POST", signal, body: JSON.stringify(body),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", ...headers },
    })
  }
  async function providerCall(path: string, payload: object, status = 200) {
    const res = await post(owner, "/v1/" + path, { appId: "books", ...payload })
    assert.equal(res.status, status)
    return res.json() as Promise<{ session: string; job: { id: string } | null }>
  }
  return { client, reader, post, caller, owner, guest, gateway, providerCall, config, books }
}

async function waitUntil(check: () => boolean | Promise<boolean>) {
  for (let i = 0; i < 200; i++) {
    if (await check()) return
    await sleep(10)
  }
  assert.fail("Expected server state")
}

test("gateway rejects invalid policy and malformed or unauthorized requests", async t => {
  const { caller, owner, post, gateway } = await fixture(t)
  await assert.rejects(startGateway(demoConfig(owner, owner)))
  await assert.rejects(startGateway(demoConfig("bad", owner)))
  const token = secret()
  assert.equal((await post(token, "/v1/apps", {})).status, 401)
  assert.equal((await post(caller, "/v1/apps", {}, { Origin: "https://example.org" })).status, 403)
  assert.equal((await post(caller, "/v1/apps", {}, { "Content-Type": "text/plain" })).status, 415)
  assert.equal((await post(caller, "/v1/apps", { x: "x".repeat(262144) })).status, 413)
  assert.equal((await post(caller, "/v1/register", { appId: "books", tools: bookTools })).status, 404)
  assert.equal((await post(owner, "/v1/apps", {})).status, 403)
  assert.equal((await fetch(gateway.url + "/mcp")).status, 405)
})

test("catalog and dispatch enforce both grants, schema, session and operator descriptions", async t => {
  const { reader, client, providerCall, config, gateway } = await fixture(t)
  assert.deepEqual(await client.listTools(), [])
  const [read, write] = bookTools
  await providerCall("register", { tools: [{ ...write, effect: "read" }] }, 403)
  await providerCall("register", { tools: [{ ...read, inputSchema: write.inputSchema }] }, 403)
  const old = await providerCall("register", { tools: [read] })
  const current = await providerCall("register", { tools: [{ ...read, description: "Untrusted" }, write] })
  assert.notEqual(current.session, old.session)
  await providerCall("poll", { session: old.session }, 409)
  assert.deepEqual(await reader.connectedApps(), [{ appId: "books", tools: [read] }])
  await assert.rejects(reader.call("books.bookmarkBook", { title }), /forbidden/)
  await assert.rejects(client.call("books.bookmarkBook", { title }, true), /forbidden/)
  await assert.rejects(client.call("books.searchBooks", { query: false }), /invalid/)
  await assert.rejects(client.call("books.searchBooks", { ...query, extra: "x" }), /invalid/)
  assert.equal((await providerCall("poll", { session: current.session })).job, null)
  gateway.revoke("books")
  await assert.rejects(new ErgonProvider(config).register(), /unauthorized/)
  await assert.rejects(client.call("books.searchBooks", query), /offline/)
})

test("one delivery and one claim per write, with hash-linked metadata", async t => {
  const { client, caller, owner, gateway, providerCall } = await fixture(t)
  const { session } = await providerCall("register", { tools: bookTools })
  const saved = client.call("books.bookmarkBook", { title })
  await waitUntil(() => gateway.history().at(-1)?.entry.includes("queued") ?? false)
  await assert.rejects(client.call("books.searchBooks", query), /busy/)
  const { job } = await providerCall("poll", { session })
  assert.ok(job)
  const request = { session, id: job.id }
  assert.equal((await providerCall("poll", { session })).job, null)
  const finish = { ...request, ok: true, value: title }
  await providerCall("finish", finish, 409)
  await providerCall("claim", request)
  await providerCall("claim", request, 409)
  await providerCall("finish", finish)
  await providerCall("finish", finish, 409)
  assert.equal(await saved, title)
  let previous = ""
  for (const { entry, hash } of gateway.history()) {
    assert.equal(JSON.parse(entry).previous, previous)
    assert.equal(createHash("sha256").update(entry).digest("hex"), hash)
    for (const value of [session, owner, caller, title]) assert.ok(!entry.includes(value))
    previous = hash
  }
})

for (const mode of ["revoke", "disconnect", "timeout"] as const) {
  test("no late approval after " + mode + ", next reader still works", async t => {
    const { reader, client, config, gateway, books, caller, post } = await fixture(t, mode === "timeout" ? 600 : 4000)
    const cancel = new AbortController()
    const provider = new ErgonProvider({
      ...config,
      async approve() {
        if (mode === "revoke") gateway.revoke("assistant")
        if (mode === "disconnect") cancel.abort()
        await waitUntil(() => gateway.history().some(row => row.entry.includes(
          mode === "revoke" ? "revoked" : mode === "disconnect" ? "disconnected" : "timeout")))
        return true
      },
    })
    await provider.register()
    const result = mode === "disconnect"
      ? assert.rejects(post(caller, "/v1/call", { appId: "books", name: "bookmarkBook", arguments: { title } },
        {}, cancel.signal), { name: "AbortError" })
      : assert.rejects(client.call("books.bookmarkBook", { title }), mode === "revoke" ? /revoked/ : /timeout/)
    await Promise.all([result, waitUntil(() => provider.poll())])
    assert.equal(books.bookmarks.size, 0)
    assert.ok(!gateway.history().some(row => row.entry.includes("claimed")))
    const [answer] = await Promise.all([reader.call("books.searchBooks", query), waitUntil(() => provider.poll())])
    assert.equal(answer, title)
  })
}

test("HTTP MCP lists only reads, checks headers and calls the real host", async t => {
  const { config, post, caller } = await fixture(t)
  const provider = new ErgonProvider(config)
  await provider.register()
  const legacy = { "MCP-Protocol-Version": "2025-11-25" }
  const base = { jsonrpc: "2.0", id: 1 }
  const list = { ...base, method: "tools/list" }
  const rpc = (message: object) => post(caller, "/mcp", message, legacy)
  assert.equal((await post(caller, "/mcp", list)).status, 400)
  assert.equal((await rpc({ jsonrpc: "2.0", method: "notifications/initialized" })).status, 202)
  const info = await (await rpc(list)).json()
  assert.equal(info.result.tools.length, 1)
  assert.equal(info.result.tools[0].name, "books-searchBooks")
  const call = (name: string, args: object) =>
    rpc({ ...base, method: "tools/call", params: { name, arguments: args } })
  assert.equal((await (await call("books-bookmarkBook", { title })).json()).error.code, -32602)
  const [res] = await Promise.all([call("books-searchBooks", query), waitUntil(() => provider.poll())])
  assert.deepEqual((await res.json()).result.structuredContent, { value: title })
})

test("two providers can share a tool name without crossing client grants", async t => {
  const alpha = secret(), beta = secret(), scoped = secret(), both = secret()
  const read = [bookTools[0]]
  const gateway = await startGateway({
    providers: [{ appId: "alpha", tools: read, token: alpha }, { appId: "beta", tools: read, token: beta }],
    clients: [
      { name: "limited", token: scoped, allow: ["beta.searchBooks"] },
      { name: "both", token: both, allow: ["alpha.searchBooks", "beta.searchBooks"] },
    ],
  })
  t.after(() => gateway.close())
  const { url } = gateway
  const a = new ErgonProvider({ url, token: alpha, appId: "alpha", tools: read, run: async () => "A" })
  const b = new ErgonProvider({ url, token: beta, appId: "beta", tools: read, run: async () => "B" })
  await a.register()
  await b.register()
  const limited = new ErgonClient({ url, token: scoped })
  assert.deepEqual((await limited.connectedApps()).map(app => app.appId), ["beta"])
  await assert.rejects(limited.call("alpha.searchBooks", query), /forbidden/)
  const client = new ErgonClient({ url, token: both })
  assert.deepEqual((await client.connectedApps()).map(app => app.appId), ["alpha", "beta"])
  const [first, second] = await Promise.all([
    client.call("alpha.searchBooks", query), limited.call("beta.searchBooks", query),
    waitUntil(() => b.poll()), waitUntil(() => a.poll()),
  ])
  assert.deepEqual([first, second], ["A", "B"])
})
