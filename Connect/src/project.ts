import { execFileSync } from "node:child_process"
import { lstatSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs"
import { basename, dirname, join, relative, resolve } from "node:path"
import { pathToFileURL } from "node:url"
import { runStdio } from "./framing.ts"
import { localRead } from "./mcp.ts"
import { parseTools, validateArgs, type Tool } from "./sdk.ts"
import { verifyCodex } from "./verify.ts"

const action = `export function countWords(text) {
  return text.trim().split(/\\s+/u).filter(Boolean).length
}
`
const example: Tool = {
  name: "countWords", description: "Count whitespace-separated words.", effect: "read", outputType: "integer",
  inputSchema: { type: "object", properties: { text: { type: "string" } },
    required: ["text"], additionalProperties: false },
}
const fixture = { tool: example.name, input: { text: "Hello Ergon" }, expected: 2 }
const swiftHost = `import Ergon
import ErgonMCP
import Foundation

func countWords(text: String) -> Int {
    text.split(whereSeparator: \\.isWhitespace).count
}

@main @MainActor
struct Host {
    static func main() async throws {
        let tool = DynamicTool.read("countWords", description: "Count whitespace-separated words.",
                                    argument: "text", run: countWords)
        let group = Toolset(name: "local", description: "Text tools", dynamicTools: [tool])
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try MCPServer(toolsets: [group], exposing: ["countWords"],
                                   receiptsURL: folder.appending(path: "reads.jsonl"))
        while let line = readLine() {
            if let reply = await server.handle(line) {
                try FileHandle.standardOutput.write(contentsOf: Data((reply + "\\n").utf8))
            }
        }
    }
}
`

function swiftPackage(root: string, directory: string) {
  const path = realpathSync(root)
  if (/[\x00-\x1f\\"]/.test(path) || !lstatSync(join(path, "Sources/ErgonMCP")).isDirectory()) throw new Error()
  const dependency = relative(join(realpathSync(dirname(resolve(directory))), basename(resolve(directory))), path)
  if (/[\x00-\x1f\\"]/.test(dependency)) throw new Error()
  return `// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "LocalRead",
    platforms: [.macOS("26.0")],
    dependencies: [.package(name: "Ergon", path: "${dependency}")],
    targets: [
        .executableTarget(name: "LocalRead", dependencies: [
            .product(name: "Ergon", package: "Ergon"),
            .product(name: "ErgonMCP", package: "Ergon"),
        ])
    ]
)
`
}

function json(data: object) { return JSON.stringify(data, null, 2) + "\n" }

export function initialize(directory: string, swift?: string) {
  const manifest = swift === undefined ? undefined : swiftPackage(swift, directory)
  const write = (file: string, text: string) =>
    writeFileSync(join(directory, file), text, { flag: "wx", mode: 0o600 })
  // One new project. Never merge scaffolding into an existing directory.
  mkdirSync(directory, { mode: 0o700 })
  if (manifest) {
    mkdirSync(join(directory, "Sources"))
    mkdirSync(join(directory, "Sources/LocalRead"))
    write("Package.swift", manifest)
    write("Sources/LocalRead/Host.swift", swiftHost)
    write(".gitignore", ".build/\n.swiftpm/\n")
  } else {
    write("action.mjs", action)
    write("tool.json", json(example))
  }
  write("case.json", json(fixture))
}

function read(path: string): unknown {
  const stat = lstatSync(path)
  if (!stat.isFile() || stat.size > 65536) throw new Error()
  return JSON.parse(readFileSync(path, "utf8"))
}

function toolAt(root: string) {
  const [tool] = parseTools([read(join(root, "tool.json"))])
  if (tool.effect !== "read" || !lstatSync(join(root, "action.mjs")).isFile()) throw new Error()
  return tool
}

export async function serve(root: string) {
  const tool = toolAt(root)
  const actions: unknown = await import(pathToFileURL(resolve(root, "action.mjs")).href)
  if (!actions || typeof actions !== "object" || !Object.hasOwn(actions, tool.name)) throw new Error()
  const run: unknown = (actions as Record<string, unknown>)[tool.name]
  if (typeof run !== "function") throw new Error()
  await runStdio(localRead(tool, args => run(...tool.inputSchema.required.map(key => args[key]))))
}

function plan(target: string[]) {
  if (target[0] === "--case" && target.length >= 4 && target[2] === "--") {
    return { file: target[1], command: target[3], args: target.slice(4) }
  }
  if (target.length !== 1 || target[0].startsWith("-")) throw new Error()
  const root = resolve(target[0])
  const file = join(root, "case.json")
  if (lstatSync(join(root, "Package.swift"), { throwIfNoEntry: false })?.isFile()) {
    return { file, command: join(root, ".build/debug/LocalRead"), args: [], build: root }
  }
  const cli = realpathSync(process.argv[1])
  const flags = cli.endsWith(".ts") ? ["--experimental-strip-types"] : []
  return { file, command: process.execPath, args: [...flags, cli, "serve", root], tool: toolAt(root) }
}

export async function verify(target: string[], repeat: number) {
  const config = plan(target)
  const value = read(config.file)
  if (!value || typeof value !== "object" || Array.isArray(value)
    || Object.keys(value).length !== 3 || !("tool" in value) || !("input" in value) || !("expected" in value)
    || typeof value.tool !== "string" || typeof value.input !== "object" || !value.input || Array.isArray(value.input)
    || !["string", "number", "boolean"].includes(typeof value.expected)) throw new Error()
  if (config.tool) {
    if (config.tool.name !== value.tool) throw new Error()
    validateArgs(config.tool, value.input)
  }
  let buildMs = 0
  if (config.build) {
    const before = performance.now()
    try {
      execFileSync("swift", ["build", "--product", "LocalRead"], {
        cwd: config.build, stdio: "ignore", timeout: 180000,
      })
    } catch { throw new ProjectError("Swift build failed. Run swift build --product LocalRead in the project for details.") }
    buildMs = performance.now() - before
  }
  const timings = await verifyCodex({
    command: config.command, args: config.args, tool: value.tool, input: value.input as Record<string, unknown>,
    expected: value.expected as string | number | boolean, repeat,
  }).catch(error => { throw new ProjectError(error.message) })
  const sorted = [...timings.warmMs].sort((a, b) => a - b)
  const percentile = (p: number) => sorted[Math.ceil(sorted.length * p) - 1] ?? null
  return { tool: value.tool, verified: true, buildMs, ...timings, warmMedianMs: percentile(0.5), warmP95Ms: percentile(0.95) }
}

export class ProjectError extends Error {}
