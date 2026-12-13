import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { test } from "node:test"
import { setTimeout as wait } from "node:timers/promises"
import { demoConfig, startGateway } from "../../src/gateway.ts"
import { ErgonClient } from "../../src/sdk.ts"
import { openapi, startBooks } from "./books.ts"

test("Only the reviewed GET crosses the gateway and only the title returns", { timeout: 10000 }, async t => {
  const clientToken = randomBytes(32).toString("hex")
  const providerToken = randomBytes(32).toString("hex")
  const gateway = await startGateway(demoConfig(clientToken, providerToken))
  t.after(() => gateway.close())
  const books = await startBooks()
  t.after(() => books.close())
  const raw = await fetch(books.origin + "/search?query=Swift")
  assert.deepEqual(await raw.json(), { title: "Swift by Example", internalId: 42 })

  const provider = books.provider(gateway.url, providerToken)
  await provider.register()
  const client = new ErgonClient({ url: gateway.url, token: clientToken })
  const tools = await client.listTools()
  assert.equal(tools.length, 1)
  const operation = openapi.paths["/search"].get
  assert.equal(tools[0]?.name, operation.operationId)
  assert.deepEqual(tools[0]?.inputSchema.required, ["query"])
  assert.equal(tools[0]?.effect, "read")

  async function serveOne() {
    for (let i = 0; i < 100; i++) {
      if (await provider.poll()) return
      await wait(20)
    }
    assert.fail("Expected a job")
  }

  for (const [query, expected] of [["Swift", "Swift by Example"], ["Swift&query=Trees", "No matching book."]] as const) {
    const [value] = await Promise.all([client.call("books.searchBooks", { query }, true), serveOne()])
    assert.equal(value, expected)
  }
  await assert.rejects(client.call("books.searchBooks", { query: "Swift", url: books.origin }), /invalid/)
  await assert.rejects(client.call("books.bookmarkBook", { title: "Swift by Example" }), /offline/)
  assert.equal(await provider.poll(), false)
})
