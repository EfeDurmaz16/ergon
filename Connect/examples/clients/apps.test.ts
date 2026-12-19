import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { fileURLToPath } from "node:url"
import { doctor, renderClaudeDesktop, renderCodex, resolveApp, writeSettings } from "./apps.ts"
import { checkCodex } from "./codex-apps.ts"
import { fakeApp } from "./fixture.ts"

function scratch(t: test.TestContext) {
  const dir = mkdtempSync(join(tmpdir(), "ergon apps "))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

test("app bundles with spaces resolve to their executable and a safe id", t => {
  const dir = scratch(t)
  const app = resolveApp(fakeApp(dir, "Fixture Notes"))
  assert.equal(app.id, "fixture-notes")
  assert.ok(app.executable.endsWith("Fixture Notes.app/Contents/MacOS/Fixture Notes"))
  assert.deepEqual(app.args, ["mcp"])
  assert.equal(resolveApp(fakeApp(dir, "Other"), "custom_id").id, "custom_id")
  assert.throws(() => resolveApp(join(dir, "Missing.app")), /Info.plist/)
  assert.throws(() => resolveApp(fakeApp(dir, "Gone", "ok", "Nope").replace("Gone.app", "Gone.app/Contents/MacOS/X")), /not found/)
  assert.throws(() => resolveApp(fakeApp(dir, "Bad"), "../x"), /choose an id/)
})

test("a second app is a pure addition to both client files", t => {
  const dir = scratch(t)
  const notes = resolveApp(fakeApp(dir, "Fixture Notes"))
  const clips = resolveApp(fakeApp(dir, "Fixture Clips"))
  const one = renderCodex([notes]), two = renderCodex([notes, clips])
  assert.ok(two.startsWith(one), "Codex: first app's table is unchanged")
  assert.match(two, /\[mcp_servers\.fixture-clips\]/)
  const desktopOne = JSON.parse(renderClaudeDesktop([notes])).mcpServers
  const desktopTwo = JSON.parse(renderClaudeDesktop([notes, clips])).mcpServers
  assert.deepEqual(desktopTwo["fixture-notes"], desktopOne["fixture-notes"])
  assert.deepEqual(Object.keys(desktopTwo), ["fixture-notes", "fixture-clips"])
  assert.throws(() => renderCodex([notes, notes]), /Duplicate id/)
})

test("settings go to a new directory only", t => {
  const dir = scratch(t)
  const out = join(dir, "settings")
  writeSettings([resolveApp(fakeApp(dir, "Fixture Notes"))], out)
  assert.throws(() => writeSettings([resolveApp(fakeApp(dir, "Fixture Notes"))], out), /EEXIST/)
  const desktop = JSON.parse(readFileSync(join(out, "claude_desktop_config.json"), "utf8"))
  assert.deepEqual(desktop.mcpServers["fixture-notes"].args, ["mcp"])
  assert.match(readFileSync(join(out, "codex.toml"), "utf8"), /startup_timeout_sec = 30/)
})

test("doctor passes a working app and names each failure", { timeout: 30000 }, async t => {
  const dir = scratch(t)
  const run = (mode: string) => doctor(resolveApp(fakeApp(dir, "App " + mode, mode)), 3000)
  const ok = await run("ok")
  assert.equal(ok.ok, true, JSON.stringify(ok))
  assert.deepEqual(ok.tools, ["search"])
  const failed = (r: Awaited<ReturnType<typeof run>>) => r.checks.find(c => !c.ok)!
  assert.match(failed(await run("crash")).detail, /exited with 3.*could not open store/)
  assert.match(failed(await run("noisy")).detail, /non-JSON output.*stderr only/)
  assert.match(failed(await run("old")).detail, /2024-11-05/)
  assert.match(failed(await run("newsdk")).detail, /Ergon 9.0.0 is not a tested line/)
  assert.match(failed(await run("hang")).detail, /no reply within 3000 ms/)
  assert.equal(failed(await run("notools")).detail, "no tools exposed")
  const plain = resolveApp(fakeApp(dir, "Plain"))
  chmodSync(plain.executable, 0o644)
  assert.equal(failed(await doctor(plain)).name, "permissions")
})

test("CLI writes settings and exits non-zero on a failing app", t => {
  const dir = scratch(t)
  const cli = fileURLToPath(new URL("./apps.ts", import.meta.url))
  const node = (args: string[]) => execFileSync(process.execPath, ["--experimental-strip-types", cli, ...args],
    { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] })
  assert.match(node(["settings", join(dir, "out"), fakeApp(dir, "Fixture Notes"), "clips=" + fakeApp(dir, "Clips")]), /Review/)
  assert.match(readFileSync(join(dir, "out", "codex.toml"), "utf8"), /\[mcp_servers\.clips\]/)
  assert.match(node(["doctor", fakeApp(dir, "Fixture Notes")]), /fixture-notes: OK/)
  assert.throws(() => node(["doctor", fakeApp(dir, "Broken", "crash")]), (e: any) => e.status === 1 && /FAIL connection/.test(e.stdout))
})

test("real Codex loads the generated file for two apps and calls each", { timeout: 120000,
  skip: spawnSync("codex", ["--version"]).status !== 0 && "codex not on PATH" }, async t => {
  const dir = scratch(t)
  const out = join(dir, "settings")
  writeSettings([resolveApp(fakeApp(dir, "Fixture Notes")), resolveApp(fakeApp(dir, "Fixture Clips"))], out)
  const run = await checkCodex(join(out, "codex.toml"), [
    { server: "fixture-notes", tool: "search", arguments: { query: "Swift" }, expected: "fixture-notes: Swift" },
    { server: "fixture-clips", tool: "search", arguments: { query: "Swift" }, expected: "fixture-clips: Swift" },
  ])
  assert.deepEqual(Object.values(run.servers).map(s => s.tools), [["search"], ["search"]], JSON.stringify(run))
  assert.ok(run.calls.every(c => c.ok), JSON.stringify(run.calls))
})
