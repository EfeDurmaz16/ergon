import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import test from "node:test"
import { setTimeout as sleep } from "node:timers/promises"
import { demoConfig, startGateway } from "../../src/gateway.ts"
import { ErgonClient } from "../../src/sdk.ts"
import { shelfProvider } from "./provider.ts"

test("the gateway reaches the Swift Shelf read but cannot bookmark", { timeout: 15000 }, async () => {
  const clientToken = randomBytes(32).toString("hex")
  const providerToken = randomBytes(32).toString("hex")
  const gateway = await startGateway(demoConfig(clientToken, providerToken))
  try {
    const client = new ErgonClient({ url: gateway.url, token: clientToken })
    const provider = shelfProvider(gateway.url, providerToken)
    await provider.register()
    assert.deepEqual((await client.listTools()).map(t => t.name), ["searchBooks"])
    await assert.rejects(client.call("books.bookmarkBook", { title: "Swift by Example" }), /offline/)
    assert.equal(await provider.poll(), false)
    const [result] = await Promise.all([
      client.call("books.searchBooks", { query: "Trees" }, true),
      (async () => {
        for (let i = 0; i < 20; i++) {
          if (await provider.poll()) return
          await sleep(50)
        }
        assert.fail("No queued job")
      })(),
    ])
    assert.equal(result, "A Guide to Urban Trees")
  } finally {
    await gateway.close()
  }
})
