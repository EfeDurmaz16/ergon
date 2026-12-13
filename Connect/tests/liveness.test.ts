import { strict as assert } from "node:assert"
import { randomBytes } from "node:crypto"
import { test } from "node:test"
import { Broker } from "../src/broker.ts"
import { demoConfig } from "../src/gateway.ts"
import { bookTools } from "../src/books.ts"

test("an idle app disappears, cannot receive calls, and can return by polling", async t => {
  const client = randomBytes(32).toString("hex")
  const provider = randomBytes(32).toString("hex")
  const broker = new Broker(demoConfig(client, provider))
  const a = broker.authenticate("Bearer " + client)
  const b = broker.authenticate("Bearer " + provider)
  assert.ok(a.role === "client" && b.role === "provider")
  const view = broker.client(a, new AbortController().signal)
  let time = 0
  t.mock.method(performance, "now", () => time)
  const registered = broker.provider(b, "/v1/register", { appId: "books", tools: bookTools })
  assert.ok("session" in registered)
  assert.equal((await view.connectedApps()).length, 1)
  time = 8000
  assert.deepEqual(await view.connectedApps(), [])
  await assert.rejects(view.call("books.searchBooks", { query: "Swift" }), /offline/)
  broker.provider(b, "/v1/poll", { appId: "books", session: registered.session })
  assert.equal((await view.connectedApps()).length, 1)
  broker.close()
})
