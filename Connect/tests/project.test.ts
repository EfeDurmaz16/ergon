import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test, type TestContext } from "node:test"
import { fileURLToPath } from "node:url"
import { initialize, verify } from "../src/project.ts"
import { inspect } from "../src/inspect.ts"

function project(t: TestContext) {
  const dir = mkdtempSync(join(tmpdir(), "ergon project "))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return join(dir, "hello")
}

function serve(dir: string, name = "countWords", args: object = { text: "Hello Ergon" }) {
  const input = [
    { id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {},
      clientInfo: { name: "probe", version: "1" } } },
    { method: "notifications/initialized" },
    { id: 2, method: "tools/list" },
    { id: 3, method: "tools/call", params: { name, arguments: args } },
    { id: 4, method: "tools/call", params: { name, arguments: { ...args, approval: true } } },
  ].map(m => JSON.stringify({ jsonrpc: "2.0", ...m })).join("\n") + "\n"
  return spawnSync(process.execPath, ["--experimental-strip-types",
    fileURLToPath(new URL("../src/cli.ts", import.meta.url)), "serve", dir],
  { env: {}, timeout: 15000, input, encoding: "utf8" })
}

test("a new JS project serves only its typed read and cannot overwrite an existing project", t => {
  const dir = project(t)
  initialize(dir)
  assert.throws(() => initialize(dir))
  assert.deepEqual(inspect(dir).map(c => c.name), ["countWords"])
  const result = serve(dir)
  assert.equal(result.status, 0, result.stderr)
  const [, catalog, answer, denied] = result.stdout.trim().split("\n").map(row => JSON.parse(row))
  assert.equal(catalog.result.tools.length, 1)
  assert.equal(catalog.result.tools[0].outputSchema.properties.value.type, "integer")
  assert.equal(answer.result.structuredContent.value, 2)
  assert.equal(denied.result.isError, true)
})

test("an adapted read binds by declared field order and rejects an unsafe effect before import", t => {
  const dir = project(t)
  initialize(dir)
  const descriptor = join(dir, "tool.json")
  const tool = JSON.parse(readFileSync(descriptor, "utf8"))
  tool.name = "greater"
  tool.outputType = "boolean"
  tool.inputSchema.properties = { b: { type: "integer" }, a: { type: "integer" } }
  tool.inputSchema.required = ["a", "b"]
  writeFileSync(descriptor, JSON.stringify(tool))
  const module = join(dir, "action.mjs")
  writeFileSync(module, "export function greater(a,b) {return a>b}")
  const result = serve(dir, tool.name, { b: 3, a: 1 })
  assert.equal(result.status, 0)
  assert.equal(JSON.parse(result.stdout.split("\n")[2]).result.structuredContent.value, false)
  writeFileSync(module, "console.log('unexpected module load')")
  writeFileSync(descriptor, JSON.stringify({ ...tool, effect: "approval" }))
  const rejected = serve(dir)
  assert.equal(rejected.status, 1)
  assert.equal(rejected.stdout, "")
})

test("verification rejects malformed cases locally and never launches a guessed executable", async t => {
  const dir = project(t)
  initialize(dir)
  for (const bad of [{}, { tool: "other", input: {}, expected: true },
    { tool: "countWords", input: { text: 2 }, expected: 2 }]) {
    writeFileSync(join(dir, "case.json"), JSON.stringify(bad))
    await assert.rejects(verify([dir], 0))
  }
})

test("Swift starter points only at an explicit Ergon checkout and has a discoverable function", t => {
  const dir = project(t)
  assert.throws(() => initialize(dir, dir))
  initialize(dir, fileURLToPath(new URL("../../", import.meta.url)))
  assert.deepEqual(inspect(dir).map(c => c.name), ["countWords"])
  assert.match(readFileSync(join(dir, "Package.swift"), "utf8"), /\.package\(name: "Ergon", path:/)
})

test("a missing Codex installation leaves a usable project and a retry command", t => {
  const dir = project(t)
  const result = spawnSync(process.execPath, ["--experimental-strip-types",
    fileURLToPath(new URL("../src/cli.ts", import.meta.url)), "init", dir, "--verify"],
  { env: { PATH: dir }, timeout: 15000, encoding: "utf8" })
  assert.equal(result.status, 1)
  assert.match(result.stderr, /Project created.*Codex startup failed.*verify --client codex/)
  assert.equal(inspect(dir)[0].name, "countWords")
})
