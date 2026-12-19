import { closeSync, constants, fstatSync, lstatSync, openSync, opendirSync, readSync } from "node:fs"
import { extname, join, resolve } from "node:path"

export type Candidate = {
  file: string
  line: number
  name: string
  language: "swift" | "javascript" | "typescript"
  parameters: string[]
}

const languages = new Map<string, Candidate["language"]>([
  [".swift", "swift"], [".js", "javascript"], [".mjs", "javascript"], [".ts", "typescript"], [".mts", "typescript"],
])
const excluded = /^(node_modules|vendor|pods|carthage|build|dist|out|coverage|target|deriveddata|generated)$/i
const sensitive = /secret|credential|password|token|private[-_]?key|api[-_]?key|^env\b/i
const identifier = (s: string) => /^[A-Za-z][A-Za-z0-9_]{0,31}$/.test(s) && !Object.hasOwn(Object.prototype, s)

// Mask comments and literals before matching. Preserve newlines for source locations.
function mask(source: string, swift: boolean) {
  const output = source.split("")
  let comment = 0, quote = ""
  for (let i = 0; i < source.length;) {
    const c = source[i]
    let n = 1
    if (quote) {
      if (source.startsWith(quote, i)) {
        n = quote.length
        quote = ""
      } else if (c === "\\" && !quote.endsWith("#")) n = 2
    } else if (comment && source.startsWith("*/", i)) {
      comment--
      n = 2
    } else if ((!comment || swift) && source.startsWith("/*", i)) {
      comment++
      n = 2
    } else if (!comment) {
      if (source.startsWith("//", i)) {
        const end = source.indexOf("\n", i)
        n = (end === -1 ? source.length : end) - i
      } else if (c === '"' || (!swift && (c === "'" || c === "`"))) {
        quote = swift && source.startsWith('"""', i) ? '"""' : c
        n = quote.length
        if (swift) for (let j = i - 1; source[j] === "#"; j--) quote += "#"
      } else {
        i++
        continue
      }
    }
    for (const end = Math.min(source.length, i + n); i < end; i++) {
      if (output[i] !== "\n") output[i] = " "
    }
  }
  return output.join("")
}

function parameters(raw: string, language: Candidate["language"]) {
  const fields = raw.trim() ? raw.split(",") : []
  if (fields.length > (language === "swift" ? 2 : 8)) return
  const names: string[] = []
  for (const field of fields) {
    const value = field.trim()
    const name = language === "swift"
      ? /^(?:\w+\s+)?(\w+)\s*:\s*(?:String|Bool|Int|Double)$/.exec(value)?.[1]
      : language === "typescript" ? /^(\w+)\s*:\s*(?:string|number|boolean)$/.exec(value)?.[1] : value
    if (!name || !identifier(name) || names.includes(name)) return
    names.push(name)
  }
  return names
}

function candidates(source: string, file: string, language: Candidate["language"], results: Candidate[]) {
  const swift = language === "swift"
  const declaration = swift
    ? /[ \t]*(?:(?:public|internal)\s+)?func\s+(\w+)\s*\(([^()]{0,512})\)\s*(?:async\s+)?(?:throws\s+)?->\s*(?:String|Bool|Int|Double)\s*\{/y
    : /[ \t]*export\s+(?:async\s+)?function\s+(\w+)\s*\(([^()]{0,512})\)\s*(?::\s*(?:string|number|boolean|Promise<(?:string|number|boolean)>)\s*)?\{/y
  const code = mask(source.replace(/\r\n?|[\u2028\u2029]/g, "\n"), swift)
  let depth = 0, line = 1
  for (let i = 0; i < code.length; i++) {
    if (i === 0 || code[i - 1] === "\n") {
      if (i > 0) line++
      if (!depth) {
        declaration.lastIndex = i
        const match = declaration.exec(code)
        if (match && identifier(match[1])) {
          const names = parameters(match[2], language)
          if (names) {
            if (results.length >= 1024) throw new Error("Inspect a smaller source directory.")
            results.push({ file, line, language, name: match[1], parameters: names })
          }
        }
      }
    }
    if (code[i] === "{") depth++
    if (code[i] === "}") depth--
  }
}

// Inspect trusted local source as data. Never import the target or load project configuration.
export function inspect(root: string): Candidate[] {
  const base = resolve(root)
  if (!lstatSync(base).isDirectory()) throw new Error("Choose a directory, not a file or link.")
  const results: Candidate[] = []
  const buffer = Buffer.alloc(128 * 1024 + 1)
  let entries = 0, files = 0
  function visit(folder: string, depth: number) {
    const dir = opendirSync(join(base, folder))
    try {
      for (let entry = dir.readSync(); entry; entry = dir.readSync()) {
        if (++entries > 8192 || depth > 16) throw new Error("Inspect a smaller source directory.")
        const name = entry.name
        if (name.startsWith(".") || excluded.test(name) || sensitive.test(name) || /[\\\x00-\x1f]/.test(name)) continue
        const file = folder ? folder + "/" + name : name
        if (entry.isDirectory()) visit(file, depth + 1)
        const language = languages.get(extname(name))
        if (!entry.isFile() || !language || /\.(?:min|d)\.[^.]+$/.test(name)) continue
        if (++files > 512) throw new Error("Inspect a smaller source directory.")
        const fd = openSync(join(base, file), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
        try {
          const info = fstatSync(fd)
          if (!info.isFile() || info.size >= buffer.length || info.nlink > 1) continue
          const size = readSync(fd, buffer, 0, buffer.length, 0)
          if (size !== info.size || buffer.subarray(0, size).includes(0)) continue
          candidates(buffer.toString("utf8", 0, size), file, language, results)
        } finally { closeSync(fd) }
      }
    } finally { dir.closeSync() }
  }
  visit("", 0)
  return results.sort((a, b) => a.file === b.file ? a.line - b.line : a.file < b.file ? -1 : 1)
}
