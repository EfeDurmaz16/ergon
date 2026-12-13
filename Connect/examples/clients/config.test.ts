import assert from "node:assert/strict"
import { execFileSync, spawn } from "node:child_process"
import { randomBytes } from "node:crypto"
import { once } from "node:events"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { setTimeout as wait } from "node:timers/promises"
import { fileURLToPath } from "node:url"
import { bookTools, createBooks } from "../../src/books.ts"
import { demoConfig, startGateway } from "../../src/gateway.ts"
import { ErgonProvider } from "../../src/sdk.ts"
import { generate } from "./config.ts"

test("local configuration refuses invalid ports, missing packages and unexpected binaries", t => {
  const project = mkdtempSync(join(tmpdir(), "ergon-empty-"))
  t.after(() => rmSync(project, { recursive: true, force: true }))
  const out = join(project, "settings")
  for (const port of ["0", "65536", "4783/path", "4783\n"]) {
    assert.throws(() => generate(project, out, port), /Invalid port/)
  }
  assert.throws(() => generate(project, out), /ENOENT/)
  const pkg = join(project, "node_modules", "ergon-connect")
  mkdirSync(pkg, { recursive: true })
  writeFileSync(join(pkg, "cli.js"), "")
  writeFileSync(join(pkg, "package.json"), '{"name":"ergon-connect","bin":{"ergon-connect":"other.js"}}')
  assert.throws(() => generate(project, out), /Unexpected CLI entry/)
})

test("a packed reader command discovers and calls the live Books provider", { timeout: 30000 }, async t => {
  const project = mkdtempSync(join(tmpdir(), "ergon client "))
  t.after(() => rmSync(project, { recursive: true, force: true }))
  const archive = fileURLToPath(new URL("../../build/ergon-connect-0.1.0-alpha.1.tgz", import.meta.url))
  writeFileSync(join(project, "package.json"), '{"private":true}')
  execFileSync("npm", ["install", "--offline", "--ignore-scripts", "--no-save", "--no-package-lock",
    "--no-fund", "--no-audit", "--cache", join(project, "cache"), archive],
    { cwd: project, env: { HOME: project, PATH: process.env.PATH }, timeout: 15000 })

  const secret = () => randomBytes(32).toString("hex")
  const owner = secret(), reader = secret()
  const gateway = await startGateway(demoConfig(secret(), owner, reader))
  t.after(() => gateway.close())
  const provider = new ErgonProvider({ url: gateway.url, token: owner, appId: "books", tools: bookTools,
    run: createBooks().run })
  await provider.register()
  const output = join(project, "settings")
  generate(project, output, new URL(gateway.url).port)
  assert.throws(() => generate(project, output), /EEXIST/)
  const { command, args, env } = JSON.parse(readFileSync(join(output, ".mcp.json"), "utf8")).mcpServers.ergon
  assert.deepEqual(env, { ERGON_URL: gateway.url, ERGON_CLIENT_TOKEN: "${ERGON_CLIENT_TOKEN}" })
  assert.equal(command, process.execPath)
  assert.equal(args[1], "mcp")
  const codex = readFileSync(join(output, "codex.toml"), "utf8")
  assert.ok(codex.includes("args = " + JSON.stringify(args)))
  assert.ok(codex.includes('env_vars = ["ERGON_CLIENT_TOKEN"]'))
  assert.ok(codex.includes(gateway.url))
  const child = spawn(command, args, { cwd: project, timeout: 10000,
    env: { ERGON_URL: env.ERGON_URL, ERGON_CLIENT_TOKEN: reader } })
  const closed = once(child, "close")
  let result = ""
  child.stdout.setEncoding("utf8").on("data", chunk => { result += chunk })
  const messages = [
    { id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {},
      clientInfo: { name: "demo", version: "1" } } },
    { method: "notifications/initialized" },
    { id: 2, method: "tools/list" },
    { id: 3, method: "tools/call", params: { name: "books-searchBooks", arguments: { query: "Swift" } } },
  ]
  child.stdin.end(messages.map(m => JSON.stringify({ jsonrpc: "2.0", ...m })).join("\n") + "\n")
  for (let n = 0; n < 200 && child.exitCode === null; n++) {
    if (await provider.poll()) break
    await wait(15)
  }
  assert.equal((await closed)[0], 0)
  const replies = result.trim().split("\n").map(line => JSON.parse(line))
  assert.equal(replies.length, 3)
  assert.equal(replies[1].result.tools.length, 1)
  assert.equal(replies[1].result.tools[0].name, "books-searchBooks")
  assert.equal(replies[2].result.structuredContent.value, "Swift by Example")
})
