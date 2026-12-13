import assert from "node:assert/strict"
import { spawn } from "node:child_process"
import { randomBytes } from "node:crypto"
import { once } from "node:events"
import { fileURLToPath } from "node:url"
import { test } from "node:test"
import { demoConfig, startGateway } from "../src/gateway.ts"

const entry = fileURLToPath(new URL("../src/cli.ts", import.meta.url))
const secret = () => randomBytes(32).toString("hex")

async function run(args: string[], env: Record<string, string> = {}, input = "") {
  const child = spawn(process.execPath, ["--experimental-strip-types", entry, ...args],
    { env, timeout: 10000 })
  let output = "", error = ""
  child.stdout.on("data", chunk => { output += chunk })
  child.stderr.on("data", chunk => { error += chunk })
  child.stdin.end(input)
  const [status] = await once(child, "close")
  return { status, output, error }
}

test("CLI help, offline diagnostics and invalid arguments disclose no input", async () => {
  const token = secret()
  assert.match((await run([])).output, /ergon-connect <command>/)
  assert.match((await run(["doctor"])).output, /Gateway check skipped/)
  const bad = await run(["mcp", token])
  assert.equal(bad.status, 2)
  assert.equal(bad.output, "")
  assert.ok(!bad.error.includes(token))
  assert.equal((await run(["doctor"], { ERGON_CLIENT_TOKEN: token })).status, 1)
})

test("doctor checks actual gateway permissions without printing secrets", async t => {
  const token = secret()
  const gateway = await startGateway(demoConfig(secret(), secret(), token))
  t.after(() => gateway.close())
  const env = { ERGON_URL: gateway.url, ERGON_CLIENT_TOKEN: token }
  const ok = await run(["doctor"], env)
  assert.equal(ok.status, 0)
  assert.match(ok.output, /Discovery OK. Apps 0, tools 0/)
  gateway.revoke("reader")
  const denied = await run(["doctor"], env)
  assert.equal(denied.status, 1)
  for (const result of [ok, denied]) assert.ok(!(result.output + result.error).includes(token))
})

test("CLI MCP prints only JSON-RPC replies", async () => {
  const result = await run(["mcp"], { ERGON_CLIENT_TOKEN: secret() },
    '{"jsonrpc":"2.0","id":71,"method":"ping"}\n')
  assert.equal(result.status, 0)
  assert.deepEqual(JSON.parse(result.output), { jsonrpc: "2.0", id: 71, result: {} })
})
