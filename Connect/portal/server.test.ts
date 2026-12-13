import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { test } from "node:test"
import { startPortal } from "./server.ts"

test("the local guide serves the tested archive and a single read with aggregate activity", async t => {
  const portal = await startPortal()
  t.after(() => portal.close())
  const get = (path: string) => fetch(portal.url + path)
  for (const path of ["/", "/guide", "/chatgpt", "/app.js", "/styles.css"]) {
    const page = await get(path)
    assert.equal(page.status, 200)
    assert.match(page.headers.get("content-security-policy")!, /connect-src 'self'/)
    assert.ok((await page.text()).length > 0)
  }
  const archive = await (await get("/sdk.tgz")).arrayBuffer()
  const digest = createHash("sha256").update(Buffer.from(archive)).digest("hex")
  assert.equal(await (await get("/sdk.sha256")).text(), digest + "  ergon-connect-0.1.0-alpha.1.tgz\n")
  const catalog = await (await get("/api/catalog")).json()
  assert.equal(catalog.apps.length, 1)
  const [tool] = catalog.apps[0].tools
  assert.equal(catalog.apps[0].tools.length, 1)
  assert.equal(tool.name, "searchBooks")
  assert.equal(tool.effect, "read")
  assert.equal((await get("/v1/apps")).status, 404)
  const search = (body: object, origin = portal.url, marker = "1") => fetch(portal.url + "/api/search", {
    method: "POST", body: JSON.stringify(body),
    headers: { Origin: origin, "X-Ergon-Demo": marker, "Content-Type": "application/json" },
  })
  assert.equal((await search({ query: "Swift" }, "https://other.example.test")).status, 403)
  assert.equal((await search({ query: "Swift" }, portal.url, "")).status, 400)
  for (const body of [{ query: " " }, { query: "x".repeat(1025) }, { query: "Swift", token: "other" }]) {
    assert.equal((await search(body)).status, 400)
  }
  const result = await (await search({ query: "trees" })).json()
  assert.equal(result.value, "A Guide to Urban Trees")
  assert.ok(Number.isFinite(result.elapsedMs))
  assert.deepEqual(await (await get("/api/stats")).json(),
    { calls: 1, successes: 1, failures: 0, lastMs: result.elapsedMs })
})
