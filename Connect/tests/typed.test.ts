import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { test, type TestContext } from "node:test"
import { setTimeout as delay } from "node:timers/promises"
import { startGateway } from "../src/gateway.ts"
import { createProtectedMCP } from "../src/oauth.ts"
import { decodeOutput, ErgonClient, ErgonProvider, parseTools, type Tool } from "../src/sdk.ts"

const tool: Tool = {
  name: "check", description: "Compare two versions.", effect: "read", outputType: "boolean",
  inputSchema: { type: "object", properties: {}, required: [], additionalProperties: false },
}
const call = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "app-check", arguments: {} } }
const headers = { "Content-Type": "application/json", "MCP-Protocol-Version": "2025-11-25" }

async function fixture(t: TestContext, tools = [tool]) {
  const owner = randomBytes(32).toString("hex"), reader = randomBytes(32).toString("hex")
  const app = { appId: "app", tools, token: owner }
  const server = await startGateway({
    providers: [app], clients: [{ name: "reader", token: reader, allow: tools.map(t => "app." + t.name) }],
  }, 0, 4000)
  t.after(() => server.close())
  const post = (path: string, body: object, token = reader) => fetch(server.url + path, {
    method: "POST", headers: { ...headers, Authorization: "Bearer " + token }, body: JSON.stringify(body),
  })
  let output: string | boolean | number = false
  const config = { url: server.url, ...app, run: async () => output }
  const provider = new ErgonProvider(config)
  await provider.register()
  async function poll() {
    for (let n = 0; n < 100; n++) {
      if (await provider.poll()) return
      await delay(10)
    }
    assert.fail("No job")
  }
  return { config, reader, server, post, poll, set(value: typeof output) { output = value },
    client: new ErgonClient({ url: server.url, token: reader }) }
}

test("discovery and MCP preserve native scalar values while legacy clients get wire text", async t => {
  const types = ["boolean", "integer", "number", "string"] as const
  const tools = types.map(outputType => ({ ...tool, name: outputType, outputType }))
  const { post, client, poll, set } = await fixture(t, tools)
  const legacy = await (await post("/v1/apps", {})).json()
  assert.ok(legacy.apps[0].tools.every((item: Tool) => !("outputType" in item)))
  assert.deepEqual((await client.listTools()).map(item => item.outputType), types)
  const listed = await (await post("/mcp", { ...call, method: "tools/list", params: {} })).json()
  for (const [i, type] of types.entries()) {
    const output = [false, Number.MAX_SAFE_INTEGER, 0.5, "false"][i]
    set(output)
    assert.equal(listed.result.tools[i].outputSchema.properties.value.type, type)
    const [typed] = await Promise.all([client.callTyped("app." + type, {}, type, true), poll()])
    assert.equal(typed, output)
    const params = { name: "app-" + type }
    const [reply] = await Promise.all([post("/mcp", { ...call, params }), poll()])
    assert.deepEqual((await reply.json()).result, {
      content: [{ type: "text", text: String(output) }], structuredContent: { value: output },
    })
  }
  set(false)
  const [text] = await Promise.all([client.call("app.boolean", {}, true), poll()])
  assert.equal(text, "false")
})

test("policy, dispatch and native provider values must agree on the result type", async t => {
  const { config, client, post, poll, set } = await fixture(t)
  for (const outputType of [null, undefined, "unknown", "array"]) {
    assert.throws(() => parseTools([{ ...tool, outputType }]))
  }
  const mismatch = new ErgonProvider({ ...config, tools: [{ ...tool, outputType: "string" }] })
  await assert.rejects(mismatch.register(), /forbidden/)
  await assert.rejects(client.callTyped("app.check", {}, "number", true), /invalid/)
  const body = { appId: "app", name: "check", arguments: {}, readOnly: true }
  assert.equal((await post("/v1/call", { ...body, outputType: "number" })).status, 409)
  for (const invalid of ["false", 1, Infinity]) {
    set(invalid)
    await Promise.all([assert.rejects(client.callTyped("app.check", {}, "boolean", true), /failed/), poll()])
  }
  for (const bad of ["NaN", "Infinity", "-0", " 1", "0x01", "1.0", "1e999", ""]) {
    assert.throws(() => decodeOutput(bad, "number"))
  }
  assert.throws(() => decodeOutput("9007199254740992", "integer"))
  assert.throws(() => decodeOutput("1.5", "integer"))
  assert.throws(() => decodeOutput("FALSE", "boolean"))
})

test("a provider bypassing the SDK cannot finish a boolean with arbitrary text", async t => {
  const { config, client, post } = await fixture(t)
  const provider = (path: string, data: object) => post("/v1/" + path, { appId: "app", ...data }, config.token)
  const { session } = await (await provider("register", { tools: [tool] })).json()
  const failed = assert.rejects(client.call("app.check", {}, true), /failed/)
  let job
  for (let i = 0; i < 100 && !job; i++) {
    await delay(10)
    job = (await (await provider("poll", { session })).json()).job
  }
  assert.ok(job)
  const finish = await provider("finish", { session, id: job.id, ok: true, value: "0" })
  assert.equal(finish.status, 400)
  await failed
})

test("an OAuth catalog with the wrong output type never dispatches the call", async t => {
  const { server, reader } = await fixture(t)
  const issuer = "https://identity.example.test", resource = "https://app.example.test/mcp"
  const scope = "app:read", clientId = "client"
  const handle = createProtectedMCP({
    issuer, resource, scope, clientId, introspectionURL: issuer + "/check",
    introspectionClientId: "service", introspectionSecret: "fixture",
    app: { appId: "app", tools: [{ ...tool, outputType: "string" }] },
    bindings: [{ subject: "reader", url: server.url, token: reader }],
  })
  const real = globalThis.fetch
  t.mock.method(globalThis, "fetch", async (...args: Parameters<typeof fetch>) => args[0] === issuer + "/check"
    ? Response.json({ active: true, token_type: "Bearer", token_use: "access", iss: issuer, aud: resource,
      scope, sub: "reader", client_id: clientId, exp: Math.floor(Date.now() / 1000) + 3600 })
    : real(...args))
  const check = () => handle(new Request(resource, { method: "POST", body: JSON.stringify(call),
    headers: { ...headers, Authorization: "Bearer fixture" } }))
  assert.equal((await (await check()).json()).result.isError, true)
  // A proxy may drop the typed discovery header. Dispatch still pins the reviewed string type.
  const discovery = globalThis.fetch
  t.mock.method(globalThis, "fetch", async (...args: Parameters<typeof fetch>) => {
    if (args[0] === server.url + "/v1/apps") {
      const headers = new Headers(args[1]?.headers)
      headers.delete("X-Ergon-Typed-Outputs")
      return real(args[0], { ...args[1], headers })
    }
    return discovery(...args)
  })
  assert.equal((await (await check()).json()).result.isError, true)
  assert.ok(!server.history().some(x => x.entry.includes("queued")))
})
