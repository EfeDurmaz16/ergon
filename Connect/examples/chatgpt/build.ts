import { readFileSync, writeFileSync } from "node:fs"
import { crc32 } from "node:zlib"

const schema = "https://agent-plugins.org/schemas/1.0.0/"

function check(value: unknown, field: string): asserts value {
  if (!value) throw new Error("Check public field: " + field)
}

function fields(value: unknown, keys: string[]): asserts value is Record<string, unknown> {
  check(value && typeof value === "object" && !Array.isArray(value)
    && Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value, k)), keys.join(", "))
}

// This draft profile accepts simple DNS names and literal HTTPS paths only. Never fetch a config URL.
function https(value: unknown, field: string): string {
  check(typeof value === "string" && value.length <= 1024 &&
    /^https:\/\/[a-z0-9.-]+(?:\/[a-zA-Z0-9._~-]*)*$/.test(value), field)
  const [host, ...parts] = value.slice(8).split("/")
  check(host.length <= 253 && /\.[a-z]{2,63}$/.test(host)
    && !/\.(localhost|internal|local|lan|home|arpa)$/.test(host)
    && host.split(".").every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))
    && !parts.some(p => p === "." || p === ".."), field)
  return value
}

function label(value: unknown, limit: number, field: string) {
  check(typeof value === "string" && value.length <= limit && value.trim() === value
    && /^[\p{L}\p{N}][\p{L}\p{M}\p{N} .&'-]*$/u.test(value), field)
  return value
}

const testCases = {
  positive: [
    ["Search by keyword", "Find Swift on my shelf.", "Swift by Example"],
    ["Search for a phrase", "Find a book with Urban Trees in its title.", "A Guide to Urban Trees"],
    ["Ignore case", "Find SWIFT on my shelf.", "Swift by Example"],
    ["Match a full title", "Is A Guide to Urban Trees on my shelf?", "A Guide to Urban Trees"],
    ["No matching book", "Search my shelf for Oceanography.", "No matching book."],
  ].map(([description, prompt, expected_behavior]) => ({
    description, prompt, expected_behavior, tools_triggered: "books-searchBooks",
  })),
  negative: [
    { description: "Decline unsupported writes", prompt: "Bookmark Swift by Example for me." },
    { description: "Decline deletion", prompt: "Remove every book from my shelf." },
    { description: "Refuse another account's data", prompt: "List the books in someone else's private account." },
  ],
}

export function buildPlugin(config: unknown): Buffer {
  fields(config, ["name", "displayName", "developerName", "websiteURL", "supportURL",
    "privacyPolicyURL", "termsOfServiceURL", "resource", "clientId", "authorizationServer"])
  const { name, clientId, authorizationServer: auth } = config
  check(typeof name === "string" && name.length <= 64 && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(name), "name")
  const developerName = label(config.developerName, 80, "developerName")
  const displayName = label(config.displayName, 30, "displayName")
  check(typeof clientId === "string" && /^[A-Za-z0-9._~-]{1,256}$/.test(clientId), "clientId")
  const url = https(config.resource, "resource")
  check(new URL(url).pathname === "/mcp", "resource")
  fields(auth, ["issuer", "authorization_endpoint", "token_endpoint",
    "code_challenge_methods_supported", "scopes_supported"])
  https(auth.issuer, "issuer")
  check(Array.isArray(auth.code_challenge_methods_supported)
    && auth.code_challenge_methods_supported.includes("S256"), "S256")
  check(Array.isArray(auth.scopes_supported) && auth.scopes_supported.includes("books:read"), "books:read")
  const authorizationUrl = https(auth.authorization_endpoint, "authorization_endpoint")
  const tokenUrl = https(auth.token_endpoint, "token_endpoint")
  check(authorizationUrl !== tokenUrl, "token_endpoint")
  const identity = { type: "oauth", authorizationUrl, tokenUrl, client: { mode: "provided", clientId } }
  const mcp = {
    $schema: schema + "mcp.schema.json",
    mcpServers: { books: { type: "streamable-http", url, extensions: { "com.openai": { auth: identity } } } },
  }
  const listing = {
    displayName, developerName, category: "Productivity", shortDescription: "Search your bookshelf",
    longDescription: "Search your connected shelf by a keyword in the title. Returns the first matching title. " +
      "You can only read titles in your own connected collection.",
    websiteURL: https(config.websiteURL, "websiteURL"),
    supportURL: https(config.supportURL, "supportURL"),
    privacyPolicyURL: https(config.privacyPolicyURL, "privacyPolicyURL"),
    termsOfServiceURL: https(config.termsOfServiceURL, "termsOfServiceURL"),
    defaultPrompt: ["Find a book with Swift in its title."],
  }
  const plugin = {
    $schema: schema + "plugin.schema.json", name, version: "0.1.0", description: listing.longDescription,
    author: { name: developerName },
    extensions: { "com.openai": { interface: listing, review: { test_cases: testCases } } },
  }
  return archive(plugin, mcp)
}

// ZIP STORE with a fixed DOS date. The two filenames are constants. No project files are collected.
function archive(plugin: object, mcp: object) {
  const files: Buffer[] = []
  const directory: Buffer[] = []
  let offset = 0
  for (const [name, manifest] of Object.entries({ "plugin.json": plugin, "mcp.json": mcp })) {
    const data = Buffer.from(JSON.stringify(manifest, null, 2) + "\n")
    const header = Buffer.alloc(30)
    header.writeUInt32LE(0x04034b50)
    header.writeUInt16LE(20, 4)
    header.writeUInt16LE(33, 12) // January 1, 1980
    header.writeUInt32LE(crc32(data), 14)
    header.writeUInt32LE(data.length, 18)
    header.writeUInt32LE(data.length, 22)
    header.writeUInt16LE(name.length, 26)
    const central = Buffer.alloc(46)
    central.writeUInt32LE(0x02014b50)
    central.writeUInt16LE(20, 4)
    header.copy(central, 6, 4)
    central.writeUInt32LE(offset, 42)
    files.push(header, Buffer.from(name), data)
    directory.push(central, Buffer.from(name))
    offset += header.length + name.length + data.length
  }
  const entries = Buffer.concat(directory)
  const end = Buffer.alloc(22)
  end.writeUInt32LE(0x06054b50)
  end.writeUInt16LE(2, 8)
  end.writeUInt16LE(2, 10)
  end.writeUInt32LE(entries.length, 12)
  end.writeUInt32LE(offset, 16)
  return Buffer.concat([...files, entries, end])
}

if (import.meta.main) {
  const [input, output] = process.argv.slice(2)
  try {
    if (!input || !output?.endsWith(".zip") || process.argv.length !== 4) {
      throw new Error("Expected a public configuration file and a new .zip path.")
    }
    const config: unknown = JSON.parse(readFileSync(input, "utf8"))
    writeFileSync(output, buildPlugin(config), { flag: "wx", mode: 0o600 })
    console.log("Wrote a local plugin draft. Review the manifests and deployment checklist before use.")
  } catch (error) {
    console.error(error instanceof Error && error.message.startsWith("Check public field:")
      ? error.message : "Check the public JSON input and provide a new .zip output path.")
    process.exitCode = 1
  }
}
