import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { test } from "node:test"
import { setTimeout as wait } from "node:timers/promises"
import { bookTools } from "../../src/books.ts"
import { startGateway } from "../../src/gateway.ts"
import { ErgonClient, ErgonProvider } from "../../src/sdk.ts"
import { summarize } from "./report.ts"

const sample = { app: "a".repeat(32), source: "independent", consent: true,
  minutes: 5, daysObserved: 14, repeatDay: 7, blocker: "deployment", hostedTrial: true }

test("fixtures, withdrawal and exact duplicates never inflate counts", () => {
  const withdrawn = { app: sample.app, source: "independent", consent: false }
  assert.deepEqual(summarize([{ ...sample, source: "fixture" }, withdrawn, sample]), summarize([]))
  assert.equal(summarize([sample, sample]).independentApps, 1)
  assert.throws(() => summarize([sample, { ...sample, minutes: 4 }]))
  assert.throws(() => summarize([{ ...sample, email: "unexpected" }]))
  assert.throws(() => summarize([{ ...sample, repeatDay: 15 }]))
})

test("failed starts count and incomplete observation stays out of retention", () => {
  const result = summarize([sample,
    { ...sample, app: "b".repeat(32), minutes: null, daysObserved: 0, repeatDay: null, hostedTrial: false },
    { ...sample, app: "c".repeat(32), minutes: 8, daysObserved: 10, blocker: "auth" },
    { ...sample, app: "d".repeat(32), minutes: 9, repeatDay: null, blocker: "none", hostedTrial: false },
  ])
  assert.deepEqual(result, { independentApps: 4, activated: 3, withinFiveMinutes: 1,
    observedThroughDay14: 2, returnedDays7To14: 1, blockers: { none: 1, deployment: 2, operations: 0, auth: 1, other: 0 },
    willingToTryHosted: 2, willingWithHostingBlocker: 1 })
  assert.ok(!JSON.stringify(result).includes(sample.app))
})

test("synthetic only: ten same-name tools stay isolated by app and grant", async t => {
  const token = () => randomBytes(32).toString("hex")
  const providers = Array.from({ length: 10 }, (_, i) =>
    ({ appId: "fixture" + i, token: token(), tools: [bookTools[0]] }))
  const clients = providers.map(({ appId }, i) =>
    ({ name: "reader" + i, token: token(), allow: [appId + ".searchBooks"] }))
  const gateway = await startGateway({ providers, clients }, 0, 5000)
  t.after(() => gateway.close())
  const { url } = gateway
  const hosts = providers.map(p => new ErgonProvider({ ...p, url, run: async () => p.appId }))
  await Promise.all(hosts.map(host => host.register()))
  await Promise.all(hosts.map(async (host, i) => {
    const client = new ErgonClient({ url, token: clients[i].token })
    assert.deepEqual((await client.connectedApps()).map(a => a.appId), [providers[i].appId])
    const args = { query: "Swift" }
    await assert.rejects(client.call(clients[(i + 1) % hosts.length].allow[0], args, true), /forbidden/)
    const [result] = await Promise.all([client.call(clients[i].allow[0], args, true), (async () => {
      for (let n = 0; n < 100; n++) {
        if (await host.poll()) return
        await wait(20)
      }
      assert.fail("Missing job")
    })()])
    assert.equal(result, providers[i].appId)
  }))
})
