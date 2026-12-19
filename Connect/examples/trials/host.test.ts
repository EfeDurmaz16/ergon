import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { fileURLToPath } from "node:url"
import { validateArgs } from "../../src/sdk.ts"
import { app } from "./host.ts"

const ids = ["jq", "git", "rg", "pandoc", "sqlite", "brotli"]
const load = (id: string) => JSON.parse(readFileSync(new URL("./cases/" + id + ".json", import.meta.url), "utf8"))

test("offline fixtures pin reviewed read names, schemas and output types", async () => {
  for (const id of ["constructor", "../git", "shell"]) assert.throws(() => app(id))
  for (const id of ids) {
    const { tool, input, expected } = load(id)
    const { tools: [schema], run } = app(id)
    assert.equal(schema.effect, "read")
    assert.equal(id + "-" + schema.name, tool)
    assert.equal(typeof expected, schema.outputType === "integer" ? "number" : schema.outputType ?? "string")
    assert.deepEqual(validateArgs(schema, input), input)
    assert.throws(() => validateArgs(schema, { ...input, command: "other" }))
    await assert.rejects(run("other", input))
  }
  await assert.rejects(app("git").run("blobId", { text: "x".repeat(1025) }))
})

for (const id of ids) test("installed read via stdio: " + id,
  { skip: process.env.ERGON_TRIALS !== "1" }, () => {
    const { tool, input, expected } = load(id)
    const messages = [
      { id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {},
        clientInfo: { name: "trial", version: "1" } } },
      { method: "notifications/initialized" },
      { id: 2, method: "tools/list" },
      { id: 3, method: "tools/call", params: { name: tool, arguments: input } },
      { id: 4, method: "tools/call", params: { name: tool, arguments: { ...input, file: "other" } } },
    ]
    const host = fileURLToPath(new URL("./host.ts", import.meta.url))
    const result = execFileSync(process.execPath, ["--experimental-strip-types", host, id], {
      input: messages.map(m => JSON.stringify({ jsonrpc: "2.0", ...m })).join("\n") + "\n",
      encoding: "utf8", timeout: 15000, cwd: "/", env: {},
    })
    const [, catalog, read, denied] = result.trim().split("\n").map(line => JSON.parse(line))
    assert.equal(catalog.result.tools.length, 1)
    assert.equal(catalog.result.tools[0].name, tool)
    assert.equal(catalog.result.tools[0].annotations.readOnlyHint, true)
    assert.equal(read.result.structuredContent.value, expected)
    assert.equal(denied.result.isError, true)
  })
