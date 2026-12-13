// Compile into fresh staging, then test the exact archive outside the source tree.
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { createHash } from "node:crypto"
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

const root = fileURLToPath(new URL("../", import.meta.url))
const temp = mkdtempSync(join(tmpdir(), "ergon-pack-"))
const stage = join(temp, "stage")
const consumer = join(temp, "consumer")
const modules = ["sdk", "books", "gateway", "mcp", "oauth"]
const files = [...modules, "project", "inspect", "verify", "framing", "broker", "cli", "demo", "stdio"].flatMap(name => [name + ".js", name + ".d.ts"])
const manifest = {
  name: "ergon-connect", version: "0.1.0-alpha.1", private: true, license: "MIT",
  engines: { node: ">=22.18" }, type: "module", types: "./sdk.d.ts", files,
  bin: { "ergon-connect": "cli.js" },
  exports: Object.fromEntries(modules.map(name => [
    name === "sdk" ? "." : "./" + name,
    { types: "./" + name + ".d.ts", import: "./" + name + ".js" },
  ])),
}

function npm(cwd, ...args) {
  execFileSync("npm", [...args, "--offline", "--ignore-scripts", "--no-audit", "--no-fund",
    "--cache", join(temp, "cache")], { cwd, stdio: "inherit" })
}

function compile(cwd, ...args) {
  execFileSync(process.execPath, [join(root, "node_modules/typescript/bin/tsc"),
    "--strict", "--target", "ES2022", "--module", "NodeNext", "--noEmitOnError", ...args],
  { cwd, stdio: "inherit" })
}

try {
  mkdirSync(stage)
  mkdirSync(consumer)
  compile(root, "--types", "node", "--rewriteRelativeImportExtensions", "--declaration",
    "--outDir", stage, "src/cli.ts", ...modules.map(name => "src/" + name + ".ts"))
  chmodSync(join(stage, "cli.js"), 0o755)
  copyFileSync(join(root, "../LICENSE"), join(stage, "LICENSE"))
  copyFileSync(join(root, "packaging/README.md"), join(stage, "README.md"))
  writeFileSync(join(stage, "package.json"), JSON.stringify(manifest, null, 2) + "\n")
  npm(stage, "pack", "--pack-destination", temp, "--silent")
  const filename = manifest.name + "-" + manifest.version + ".tgz"
  const archive = join(temp, filename)

  writeFileSync(join(consumer, "package.json"), '{"private":true,"type":"module"}\n')
  npm(consumer, "install", "--no-save", "--no-package-lock", archive)
  assert.deepEqual(readdirSync(join(consumer, "node_modules", manifest.name)).sort(),
    ["LICENSE", "README.md", "package.json", ...files].sort())
  copyFileSync(join(root, "packaging/consumer.mts"), join(consumer, "consumer.mts"))
  compile(consumer, "--typeRoots", "./node_modules/@types", "consumer.mts")
  execFileSync(process.execPath, ["consumer.mjs"], { cwd: consumer, stdio: "inherit", timeout: 15000 })

  execFileSync(process.execPath, ["--input-type=module", "-e",
    'import { createProtectedMCP } from "ergon-connect/oauth"; if (typeof createProtectedMCP !== "function") process.exit(1)'],
    { cwd: consumer, stdio: "inherit" })

  const cli = (command, input = "", env = {}) => execFileSync("npx", [
    "--offline", "--no", "--ignore-scripts", "--cache", join(temp, "cache"), manifest.name, ...[command].flat(),
  ], { cwd: consumer, input, env: { PATH: process.env.PATH, HOME: temp, ...env }, encoding: "utf8", timeout: 15000 }).trim()
  assert.equal(cli("--version"), manifest.version)
  assert.equal(JSON.parse(cli(["init", "sample"])).created, true)
  assert.equal(JSON.parse(cli(["inspect", "sample"]))[0].name, "countWords")
  const messages = [
    { id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {},
      clientInfo: { name: "smoke", version: "1" } } },
    { method: "notifications/initialized" },
    { id: 2, method: "tools/call", params: { name: "countWords", arguments: { text: "Hello Ergon" } } },
  ].map(m => JSON.stringify({ jsonrpc: "2.0", ...m })).join("\n") + "\n"
  const reply = cli(["serve", "sample"], messages).split("\n").at(-1)
  assert.equal(JSON.parse(reply).result.structuredContent.value, 2)
  assert.match(cli("doctor"), /Gateway check skipped/)
  assert.match(cli("demo"), /Revoked access verified/)
  const ping = cli("mcp", '{"jsonrpc":"2.0","id":1,"method":"ping"}\n', { ERGON_CLIENT_TOKEN: "x".repeat(32) })
  assert.deepEqual(JSON.parse(ping), { jsonrpc: "2.0", id: 1, result: {} })

  mkdirSync(join(root, "build"), { recursive: true })
  copyFileSync(archive, join(root, "build", filename))
  const sha = createHash("sha256").update(readFileSync(archive)).digest("hex")
  writeFileSync(join(root, "build", filename + ".sha256"), sha + "  " + filename + "\n")
  console.log("Verified build/" + filename, sha)
} finally {
  rmSync(temp, { recursive: true, force: true })
}
