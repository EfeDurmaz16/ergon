import { execFileSync, spawnSync } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { doctor, resolveApp, writeSettings, type App, type Report } from "./apps.ts"
import { checkCodex, type Call } from "./codex-apps.ts"
import { fakeApp } from "./fixture.ts"

// Record what changes on the client side when a second app is connected.
// Usage: two-apps.ts <evidence-dir> [first.app second.app calls.json]
// Without apps it uses protocol fixtures and labels the record that way.
const [evidence, first, second, callsFile] = process.argv.slice(2)
if (!evidence || (first && !callsFile)) {
  console.error("Usage: two-apps.ts <new evidence dir> [First.app Second.app calls.json]")
  process.exit(2)
}
const work = mkdtempSync(join(tmpdir(), "ergon two apps "))
const fixture = !first
const apps: App[] = fixture
  ? [resolveApp(fakeApp(work, "Fixture Notes")), resolveApp(fakeApp(work, "Fixture Clips"))]
  : [resolveApp(first), resolveApp(second)]
mkdirSync(evidence)
writeSettings(apps.slice(0, 1), join(evidence, "one-app"))
writeSettings(apps, join(evidence, "two-apps"))
const diff = (name: string) => spawnSync("diff", ["-u", "--label", "one-app/" + name, "--label", "two-apps/" + name,
  join(evidence, "one-app", name), join(evidence, "two-apps", name)], { encoding: "utf8" }).stdout
const reports: Report[] = []
for (const app of apps) reports.push(await doctor(app))
const calls: Call[] = fixture ? apps.map(a => ({ server: a.id, tool: "search", arguments: { query: "Swift" },
  expected: a.id + ": Swift" })) : JSON.parse(readFileSync(callsFile, "utf8"))
const codex = spawnSync("codex", ["--version"], { encoding: "utf8" })
const run = codex.status === 0 ? await checkCodex(join(evidence, "two-apps", "codex.toml"), calls) : "codex not on PATH"
const record = {
  kind: fixture ? "protocol fixture apps, real Codex client" : "apps built with Ergon, real Codex client",
  codexVersion: codex.stdout?.trim(), node: process.version,
  macOS: execFileSync("sw_vers", ["-productVersion"], { encoding: "utf8" }).trim(),
  date: new Date().toISOString(), doctor: reports, codex: run,
}
const scrub = (s: string) => s.split(realpathSync(work)).join("$APPS").split(work).join("$APPS")
writeFileSync(join(evidence, "client-diff.patch"), scrub(diff("codex.toml") + diff("claude_desktop_config.json")))
writeFileSync(join(evidence, "run.json"), scrub(JSON.stringify(record, null, 2)) + "\n")
for (const dir of ["one-app", "two-apps"]) for (const name of ["codex.toml", "claude_desktop_config.json"]) {
  const path = join(evidence, dir, name)
  writeFileSync(path, scrub(readFileSync(path, "utf8")))
}
console.log(readFileSync(join(evidence, "client-diff.patch"), "utf8"))
console.log(record.kind + ": " + (typeof run === "string" ? run : run.calls.map(c => c.server + " " + (c.ok ? "ok" : "FAILED")).join(", ")))
