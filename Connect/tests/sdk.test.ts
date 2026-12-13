import assert from "node:assert/strict"
import { test, type TestContext } from "node:test"
import { bookTools, createBooks } from "../src/books.ts"
import { ErgonClient, ErgonProvider, parseTools, validateArgs, validateValue } from "../src/sdk.ts"

const peer = { url: "http://127.0.0.1:4783", token: "p".repeat(32) }
const title = "Swift by Example"
const app = { appId: "books", tools: bookTools }
const job = { id: "j1", caller: "assistant", name: "bookmarkBook", arguments: { title } }

function gateway(t: TestContext, ...responses: { status?: number; data: unknown }[]) {
  const requests: { url: string; body: unknown }[] = []
  t.mock.method(globalThis, "fetch", async (url: string, options: RequestInit) => {
    assert.equal(options.method, "POST")
    assert.equal(options.redirect, "error")
    assert.equal(options.credentials, "omit")
    assert.equal(new Headers(options.headers).get("Authorization"), "Bearer " + peer.token)
    requests.push({ url, body: JSON.parse(String(options.body)) })
    const result = responses.shift()
    assert.ok(result)
    return Response.json(result.data, { status: result.status ?? 200 })
  })
  return requests
}

test("schemas are exact and bounded, including required fields and UTF-8 lengths", () => {
  const tool = bookTools[0]!
  const schema = tool.inputSchema
  for (const bad of [
    [], Array(17).fill(tool), [tool, tool], [{ ...tool, effect: "write" }],
    [{ ...tool, name: "constructor" }], [{ ...tool, description: "📚".repeat(65) }],
    [{ ...tool, inputSchema: { ...schema, additionalProperties: true } }],
    [{ ...tool, inputSchema: { ...schema, required: [] } }],
    [{ ...tool, inputSchema: { ...schema, required: ["query", "query"] } }],
    [{ ...tool, inputSchema: { ...schema, properties: { query: { type: "string", default: "" } } } }],
  ]) assert.throws(() => parseTools(bad))
  assert.deepEqual(parseTools(bookTools), bookTools)
  const integer = { ...tool, inputSchema: { ...schema, properties: { query: { type: "integer" as const } } } }
  assert.equal(validateArgs(integer, { query: 0 }).query, 0)
  for (const query of [NaN, Infinity, 1.5, 2 ** 53, "1"]) {
    assert.throws(() => validateArgs(integer, { query }))
  }
  assert.equal(validateValue("📚".repeat(1024)).length, 2048)
  assert.throws(() => validateValue("📚".repeat(1024) + "!"))
})

test("client checks origin, arguments, discovery, read-only dispatch and replies", async t => {
  const sent = gateway(t, { data: { apps: [app] } }, { data: { value: title } },
    { data: { apps: [app, app] } }, { data: { value: 42 } })
  for (const url of ["http://example.org", "http://127.0.0.1@evil.example", "https://example.org?x", peer.url + "/"]) {
    assert.throws(() => new ErgonClient({ ...peer, url }))
  }
  assert.throws(() => new ErgonClient({ ...peer, token: "" }))
  const client = new ErgonClient(peer)
  await assert.rejects(client.call("books.foo.x", {}))
  await assert.rejects(client.call("books.foo", { n: Infinity }))
  assert.equal(sent.length, 0)
  assert.deepEqual(await client.listTools(), bookTools.map(tool => ({ ...tool, appId: "books" })))
  assert.equal(await client.call("books.searchBooks", { query: "Swift" }, true), title)
  assert.deepEqual(sent[1], { url: peer.url + "/v1/call",
    body: { appId: "books", name: "searchBooks", arguments: { query: "Swift" }, readOnly: true } })
  await assert.rejects(client.connectedApps())
  await assert.rejects(client.call("books.searchBooks", { query: "Swift" }))
})

test("provider validates and freezes the exact request before authorizing a write", async t => {
  const sent = gateway(t, { data: { session: "s" } }, { data: { job } },
    { data: { ok: true } }, { data: { ok: true } })
  const books = createBooks()
  const tools = structuredClone(bookTools)
  const provider = new ErgonProvider({ ...peer, ...app, tools, run: books.run,
    approve: async (caller, name, args) => {
      assert.equal(caller, job.caller)
      assert.equal(name, job.name)
      assert.throws(() => { args.title = "A Guide to Urban Trees" })
      return args.title === title
    },
  })
  tools[1]!.effect = "read"
  await assert.rejects(provider.poll())
  await provider.register()
  const first = provider.poll()
  await assert.rejects(provider.poll())
  assert.equal(await first, true)
  assert.deepEqual(sent[2], { url: peer.url + "/v1/claim", body: { appId: "books", session: "s", id: "j1" } })
  assert.deepEqual(sent[3]?.body, { appId: "books", session: "s", id: "j1", ok: true, value: "Bookmarked " + title })
  assert.deepEqual([...books.bookmarks], [title])
})

test("missing approval, malformed jobs and revoked claims never run the handler", async t => {
  const sent = gateway(t, { data: { session: "s" } }, { data: { job } }, { data: { ok: true } },
    { data: { job: { ...job, arguments: { title, extra: true } } } }, { data: { ok: true } },
    { data: { session: "new" } }, { data: { job } }, { status: 403, data: { error: "denied" } })
  const run = t.mock.fn(async () => "wrong")
  const provider = new ErgonProvider({ ...peer, ...app, run })
  await provider.register()
  await provider.poll()
  await provider.poll()
  const approved = new ErgonProvider({ ...peer, ...app, run, approve: async () => true })
  await approved.register()
  await assert.rejects(approved.poll(), /denied/)
  assert.deepEqual(sent[2]?.body, { appId: "books", session: "s", id: "j1", ok: false, error: "denied" })
  assert.deepEqual(sent[4]?.body, { appId: "books", session: "s", id: "j1", ok: false, error: "failed" })
  assert.equal(sent.length, 8)
  assert.equal(run.mock.callCount(), 0)
})

test("expired claims and finishes leave the session usable, stale sessions fail", async t => {
  const expired = { status: 409, data: { error: "expired" } }
  const stale = { status: 409, data: { error: "stale" } }
  const read = { data: { job: { ...job, name: "searchBooks", arguments: { query: "Swift" } } } }
  const sent = gateway(t, { data: { session: "s" } }, { data: { job } }, expired,
    read, expired, { data: { job: null } }, read, stale, { data: { job } }, stale, expired)
  const run = t.mock.fn(async () => title)
  const provider = new ErgonProvider({ ...peer, ...app, run, approve: async () => true })
  await provider.register()
  assert.equal(await provider.poll(), true)
  assert.equal(run.mock.callCount(), 0)
  assert.equal(await provider.poll(), true)
  assert.equal(run.mock.callCount(), 1)
  assert.equal(await provider.poll(), false)
  await assert.rejects(provider.poll(), /stale/)
  await assert.rejects(provider.poll(), /stale/)
  await assert.rejects(provider.poll(), /expired/)
  assert.equal(run.mock.callCount(), 2)
  assert.equal(sent.length, 11)
})

test("oversized replies are rejected before draining a stream", async t => {
  const responses = [
    new Response("{}", { headers: { "content-length": "1048577" } }),
    new Response("{}", { headers: { "content-encoding": "gzip" } }),
    new Response(new ReadableStream({
      start(controller) {
        controller.enqueue(new Uint8Array(1048576))
        controller.enqueue(new Uint8Array(1))
        // A client waiting for the complete body would hang.
      },
    })),
  ]
  t.mock.method(globalThis, "fetch", async () => responses.shift())
  const client = new ErgonClient(peer)
  for (let i = 0; i < 3; i++) await assert.rejects(client.connectedApps(), /invalid/)
})
