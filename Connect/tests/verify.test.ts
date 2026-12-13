import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { verifyCodex } from "../src/verify.ts"

const request = { command: process.execPath, args: [], tool: "version", input: { text: "fixture-only" }, expected: true, repeat: 2 }

test("reject invalid verification options before launching a process", async () => {
  for (const change of [{ repeat: -1 }, { repeat: 101 }, { command: "relative" }, { args: ["bad\npath"] }, { expected: NaN }]) {
    await assert.rejects(verifyCodex({ ...request, ...change }), /absolute server path/)
  }
})

// A separate executable exercises the wire protocol, isolated environment and cleanup without installing Codex.
test("Codex verification measures direct reads and fails closed on unexpected responses", { skip: process.platform === "win32" }, async t => {
  const bin = mkdtempSync(join(tmpdir(), "ergon-cli-"))
  const path = process.env.PATH
  const secret = process.env.ERGON_TEST_SECRET
  t.after(() => {
    process.env.PATH = path
    if (secret === undefined) delete process.env.ERGON_TEST_SECRET
    else process.env.ERGON_TEST_SECRET = secret
    rmSync(bin, { recursive: true, force: true })
  })
  process.env.PATH = bin
  process.env.ERGON_TEST_SECRET = "fixture-only"
  await assert.rejects(verifyCodex(request), /startup failed/)
  const executable = join(bin, "codex")
  writeFileSync(executable, `#!${process.execPath}
const { readFileSync } = require("node:fs")
const { createInterface } = require("node:readline")
const { HOME, CODEX_HOME } = process.env
const config = readFileSync(CODEX_HOME + "/config.toml", "utf8")
const scenario = JSON.parse(config.match(/^args = (.*)$/m)[1])[0]
if (!CODEX_HOME.startsWith(HOME + "/") || process.env.ERGON_TEST_SECRET) process.exit(1)
const reply = value => console.log(JSON.stringify(value))
createInterface({input: process.stdin}).on("line", line => {
  const { method, id, params } = JSON.parse(line)
  if (method === "initialize") return reply({ id, result: {} })
  if (method === "initialized") return
  if (method === "thread/start" && params.ephemeral) return reply({ id, result: { thread: { id: "local" } } })
  if (params.threadId !== "local") process.exit(1)
  if (method === "mcpServerStatus/list") {
    reply({ method: "notification" })
    const version = { name: "version", annotations: { readOnlyHint: scenario !== "write" } }
    const data = [{ name: "ergon", runtimeStatus: "connected", tools: { version } }]
    return reply({ id, result: { data } })
  }
  if (method !== "mcpServer/tool/call" || params.server !== "ergon" || params.tool !== "version") process.exit(1)
  if (scenario === "error") return reply({ id, error: { message: params.arguments.text } })
  const value = scenario === "late" && id === 6 ? "true" : true
  reply({ id, result: { isError: scenario === "failed", structuredContent: { value } } })
})
`, { mode: 0o700 })
  const run = (scenario: string) => verifyCodex({ ...request, args: [scenario] })
  const result = await run("success")
  assert.equal(result.warmMs.length, 2)
  for (const ms of [result.startupMs, result.discoveryMs, result.firstCallMs, ...result.warmMs]) assert.ok(ms >= 0)
  await assert.rejects(run("write"), /read-only/)
  await assert.rejects(verifyCodex({ ...request, tool: "unlisted" }), /Discovery failed/)
  await assert.rejects(run("late"), /Unexpected structured result/)
  await assert.rejects(run("failed"), /Tool call failed/)
  await assert.rejects(run("error"), { message: "Tool call failed. Check the input schema and provider availability." })
})
