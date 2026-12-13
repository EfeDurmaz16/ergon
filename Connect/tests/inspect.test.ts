import assert from "node:assert/strict"
import { existsSync, linkSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { test, type TestContext } from "node:test"
import { inspect } from "../src/inspect.ts"

function fixture(t: TestContext) {
  const dir = mkdtempSync(join(tmpdir(), "ergon-inspect-"))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const root = join(dir, "project")
  function save(file: string, contents: string) {
    const path = join(root, file)
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, contents)
    return path
  }
  return { root, save }
}

test("inspect finds top-level signatures in stable source order without running the project", t => {
  const { root, save } = fixture(t)
  const marker = join(root, "executed")
  save("z.js", [
    'import { writeFileSync } from "node:fs"',
    'writeFileSync(' + JSON.stringify(marker) + ', "unsafe")',
    'export function isNewer(candidate, current) { return false }',
    'export function status() { return "hidden body" }',
  ].join("\r\n"))
  save("a.swift", [
    "func countWords(text: String) -> Int { 0 }", "",
    "public func near(_ value: Double,",
    "                 to target: Int) async throws -> Bool { false }",
  ].join("\n"))
  save("src/util.ts", "export async function lookup(id: number): Promise<string> { throw Error() }")
  const expected = [
    { file: "a.swift", line: 1, name: "countWords", language: "swift", parameters: ["text"] },
    { file: "a.swift", line: 3, name: "near", language: "swift", parameters: ["value", "target"] },
    { file: "src/util.ts", line: 1, name: "lookup", language: "typescript", parameters: ["id"] },
    { file: "z.js", line: 3, name: "isNewer", language: "javascript", parameters: ["candidate", "current"] },
    { file: "z.js", line: 4, name: "status", language: "javascript", parameters: [] },
  ]
  assert.deepEqual(inspect(root), expected)
  assert.deepEqual(inspect(root), expected)
  assert.equal(existsSync(marker), false)
})

test("skip comments, strings, unsupported signatures and declarations inside types", t => {
  const { root, save } = fixture(t)
  const fake = "func fake() -> Int { 0 }"
  save("a.swift", [
    "// " + fake, "/* nested /* comment */", fake, "*/", 'let s = #"""', fake, '"""#',
    "private " + fake, "struct A {", fake, "}", "func unsupported(a: [Int]) -> Int { 0 }",
    "func tooMany(a: Int, b: Bool, c: String) -> Int { 0 }",
  ].join("\n"))
  save("b.mjs", [
    'const msg = `', "export function fake() {}", '`',
    '/*', 'export function ignored() {}', '*/',
    'function local() {}', 'export function destructure({ input }) {}',
    'export function constructor() {}', 'export function optional(x = 1) {}',
  ].join("\n"))
  save("c.mts", "export function test(arg: unknown) {}")
  assert.deepEqual(inspect(root), [])
})

test("skip links, generated files, likely secrets, binaries and large inputs", t => {
  const { root, save } = fixture(t)
  const code = "export function ignored() {}"
  for (const file of ["node_modules/a.js", ".git/a.js", "vendor/a.js", "build/a.js", "nested/secrets.js",
    "credentials/a.js", ".env.js", "privateKey.js", "entry.min.js", "test.d.ts"]) save(file, code)
  const outside = save("../external/out.js", code)
  const link = join(root, "linked")
  symlinkSync(dirname(outside), link, "dir")
  symlinkSync(outside, join(root, "alias.js"))
  linkSync(outside, join(root, "hard.js"))
  save("binary.js", code + "\0")
  save("large.js", code + " ".repeat(128 * 1024))
  assert.deepEqual(inspect(root), [])
  assert.throws(() => inspect(link), /directory/)
  assert.throws(() => inspect(outside), /directory/)
})

test("an excessive result set fails instead of emitting partial discovery", t => {
  const { root, save } = fixture(t)
  save("many.js", Array.from({ length: 1025 }, (_, i) => "export function f" + i + "() {}").join("\n"))
  assert.throws(() => inspect(root), /smaller/)
})
