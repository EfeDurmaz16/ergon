import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { buildPlugin } from "./build.ts"

const config = JSON.parse(readFileSync(new URL("./example.json", import.meta.url), "utf8")) as {
  name: string; resource: string; clientId: string; authorizationServer: Record<string, unknown>
}

test("the draft is reproducible and contains only the two portable manifests", t => {
  const dir = mkdtempSync(join(tmpdir(), "ergon-plugin-"))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const path = join(dir, "books.zip")
  const zip = buildPlugin(config)
  assert.deepEqual(zip, buildPlugin(config))
  writeFileSync(path, zip)
  const unzip = (...args: string[]) => execFileSync("unzip", args, { encoding: "utf8" })
  unzip("-t", path)
  assert.deepEqual(unzip("-Z1", path).trim().split("\n"), ["plugin.json", "mcp.json"])
  const plugin = JSON.parse(unzip("-p", path, "plugin.json"))
  assert.equal(plugin.name, config.name)
  const cases = plugin.extensions["com.openai"].review.test_cases
  assert.equal(cases.positive.length, 5)
  assert.equal(cases.negative.length, 3)
  for (const item of cases.positive) assert.equal(item.tools_triggered, "books-searchBooks")
  const mcp = JSON.parse(unzip("-p", path, "mcp.json"))
  assert.deepEqual(Object.keys(mcp.mcpServers), ["books"])
  const books = mcp.mcpServers.books
  assert.equal(books.type, "streamable-http")
  assert.equal(books.url, config.resource)
  assert.equal(books.headers, undefined)
  assert.deepEqual(books.extensions["com.openai"].auth, {
    type: "oauth", authorizationUrl: config.authorizationServer.authorization_endpoint,
    tokenUrl: config.authorizationServer.token_endpoint, client: { mode: "provided", clientId: config.clientId },
  })
})

test("reject malformed URLs, extra credentials, unreviewed fields and incompatible metadata", () => {
  for (const resource of ["http://a.test/mcp", "https://localhost/mcp", "https://127.0.0.1/mcp",
    "https://a.test/../mcp", "https://a.test/mcp?token=x", "https://user@a.test/mcp",
    "https://a.test/mcp#x", "https://a.test/v1/call", "https://a.test:443/mcp"]) {
    assert.throws(() => buildPlugin({ ...config, resource }))
  }
  for (const change of [{ headers: {} }, { clientSecret: "secret" }, { displayName: "x".repeat(31) },
    { name: "a--b" }, { privacyPolicyURL: "file:///tmp" }, { clientId: "" }, { tools: ["bookmark"] }]) {
    assert.throws(() => buildPlugin({ ...config, ...change }))
  }
  for (const change of [{ client_secret: "secret" }, { scopes_supported: ["books:write"] },
    { code_challenge_methods_supported: ["plain"] }, { token_endpoint: "http://login.test/token" }]) {
    assert.throws(() => buildPlugin({ ...config, authorizationServer: { ...config.authorizationServer, ...change } }))
  }
})

test("the CLI ignores ambient secrets and refuses to overwrite", t => {
  const cwd = mkdtempSync(join(tmpdir(), "ergon-plugin-"))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const args = ["--experimental-strip-types", join(import.meta.dirname, "build.ts"),
    join(import.meta.dirname, "example.json"), "books.zip"]
  const options = { cwd, env: { ERGON_CLIENT_TOKEN: "not-for-distribution" } }
  execFileSync(process.execPath, args, options)
  assert.deepEqual(readFileSync(join(cwd, "books.zip")), buildPlugin(config))
  assert.equal(spawnSync(process.execPath, args, options).status, 1)
})
