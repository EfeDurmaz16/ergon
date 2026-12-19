type Values = { string: string; boolean: boolean; number: number; integer: number }
type Kind = keyof Values
export type Arguments = Record<string, string | number | boolean>
export type Tool = {
  name: string
  description: string
  effect: "read" | "approval"
  outputType?: Kind
  inputSchema: {
    type: "object"
    properties: Record<string, { type: Kind }>
    required: string[]
    additionalProperties: false
  }
}
export type App = { appId: string; tools: Tool[] }
type Peer = { url: string; token: string }
type Provider = Peer & App & {
  run(name: string, args: Arguments): Promise<Values[Kind]>
  approve?(caller: string, name: string, args: Arguments): Promise<boolean>
}

function check(ok: unknown): asserts ok {
  if (!ok) throw new Error("invalid")
}

function record(value: unknown, fields?: string[]): Record<string, unknown> {
  check(value !== null && typeof value === "object" && !Array.isArray(value))
  const proto: unknown = Object.getPrototypeOf(value)
  check(proto === null || proto === Object.prototype)
  if (fields) {
    check(Object.keys(value).length === fields.length && fields.every(k => Object.prototype.hasOwnProperty.call(value, k)))
  }
  return value as Record<string, unknown>
}

function identifier(value: unknown): string {
  check(typeof value === "string" && /^[a-zA-Z][a-zA-Z0-9_]{0,31}$/.test(value))
  check(!Object.prototype.hasOwnProperty.call(Object.prototype, value))
  return value
}

function opaque(value: unknown): string {
  check(typeof value === "string" && /^[a-zA-Z0-9_-]{1,128}$/.test(value))
  return value
}

// encodeURIComponent also rejects unpaired surrogates and works without TextEncoder.
function bounded(value: unknown, limit: number): string {
  check(typeof value === "string" && value.length <= limit)
  check(encodeURIComponent(value).replace(/%../g, ".").length <= limit)
  return value
}

export function validateValue(value: unknown): string {
  return bounded(value, 4096)
}

export function parseKind(value: unknown): Kind {
  check(value === "string" || value === "boolean" || value === "number" || value === "integer")
  return value
}

// The v1 wire value stays a string, including for a native boolean or number.
export function encodeOutput(value: unknown, type: Kind = "string"): string {
  if (type === "string") return validateValue(value)
  if (type === "boolean") check(typeof value === "boolean")
  else if (type === "integer") check(Number.isSafeInteger(value))
  else check(type === "number" && Number.isFinite(value))
  return JSON.stringify(value)
}

export function decodeOutput<T extends Kind>(value: unknown, type: T): Values[T]
export function decodeOutput(value: unknown, type: Kind): Values[Kind] {
  const text = validateValue(value)
  if (type === "string") return text
  const parsed = type === "boolean" ? text === "true" : Number(text)
  check(encodeOutput(parsed, type) === text)
  return parsed
}

export function parseTools(value: unknown): Tool[] {
  check(Array.isArray(value) && value.length > 0 && value.length <= 16)
  const names = new Set<string>()
  return Array.from(value, raw => {
    const tool = record(raw)
    const keysToCheck = ["name", "description", "effect", "inputSchema"]
    const outputType = Object.prototype.hasOwnProperty.call(tool, "outputType") ? parseKind(tool.outputType) : undefined
    if (outputType) keysToCheck.push("outputType")
    record(tool, keysToCheck)
    const name = identifier(tool.name)
    check(!names.has(name))
    names.add(name)
    const description = bounded(tool.description, 256)
    check(description.trim().length > 0)
    const effect = tool.effect
    check(effect === "read" || effect === "approval")
    const schema = record(tool.inputSchema, ["type", "properties", "required", "additionalProperties"])
    check(schema.type === "object" && schema.additionalProperties === false)
    const fields = record(schema.properties)
    const required = schema.required
    check(Array.isArray(required) && required.length <= 8 && new Set(required).size === required.length)
    const keys = Array.from(required, identifier)
    record(fields, keys)
    const properties: Tool["inputSchema"]["properties"] = {}
    for (const key of keys) {
      properties[key] = { type: parseKind(record(fields[key], ["type"]).type) }
    }
    return { name, description, effect, ...(outputType && { outputType }),
      inputSchema: { type: "object", properties, required: keys, additionalProperties: false } }
  })
}

function argumentsFor(value: unknown, schema?: Tool["inputSchema"]): Arguments {
  const entries = Object.entries(record(value, schema?.required))
  check(entries.length <= 8)
  const args: Arguments = {}
  for (const [key, item] of entries) {
    identifier(key)
    const kind = schema?.properties[key]?.type
    if (kind === "integer") check(Number.isSafeInteger(item))
    else if (schema) check(typeof item === kind)
    if (typeof item === "string") validateValue(item)
    else check(typeof item === "boolean" || (typeof item === "number" && Number.isFinite(item)))
    args[key] = item
  }
  return Object.freeze(args)
}

export function validateArgs(tool: Tool, value: unknown): Arguments {
  return argumentsFor(value, tool.inputSchema)
}

class ExpiredJob extends Error {}

type StreamBody = {
  body?: { getReader(): { read(): Promise<{ done: boolean; value?: Uint8Array }> } }
}

async function responseBody(response: Response): Promise<string> {
  const max = 1024 * 1024
  const length = response.headers.get("content-length")
  check(length === null || (/^\d+$/.test(length) && Number(length) <= max))
  const encoding = response.headers.get("content-encoding")
  check(!encoding || encoding.toLowerCase() === "identity")
  const limit = length === null ? max : Number(length)
  const reader = (response as Response & StreamBody).body?.getReader()
  // React Native's non-streaming fetch has already buffered the reply.
  if (!reader) return bounded(await response.text(), limit)
  const bytes = new Uint8Array(limit)
  let offset = 0
  while (true) {
    const { done, value } = await reader.read()
    if (done) break
    check(value && offset + value.byteLength <= limit)
    bytes.set(value, offset)
    offset += value.byteLength
  }
  check(length === null || offset === limit)
  return new Response(bytes.subarray(0, offset)).text()
}

function connection({ url, token }: Peer) {
  check(typeof url === "string" && typeof token === "string" && /^[a-zA-Z0-9]{32,256}$/.test(token))
  const origin = /^(?:https:\/\/[a-zA-Z0-9.-]+|http:\/\/127\.0\.0\.1)(?::(\d{1,5}))?$/.exec(url)
  check(origin && (!origin[1] || (+origin[1] > 0 && +origin[1] <= 65535)))
  return async (path: string, payload: object, key: string): Promise<unknown> => {
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), path === "call" ? 50000 : 8000)
    try {
      const options = {
        method: "POST", redirect: "error", credentials: "omit", signal: controller.signal,
        headers: { "Content-Type": "application/json", Authorization: "Bearer " + token,
          ...(path === "apps" && { "X-Ergon-Typed-Outputs": "1" }) },
        body: JSON.stringify(payload),
      } as const
      const response = await fetch(url + "/v1/" + path, options)
      check(!response.redirected)
      const body = await responseBody(response)
      let data: unknown
      try { data = JSON.parse(body) } catch { throw new Error("invalid") }
      if (!response.ok) {
        const reason = record(data, ["error"]).error
        check(typeof reason === "string" && /^[a-z_]{1,24}$/.test(reason))
        if (response.status === 409 && reason === "expired" && (path === "claim" || path === "finish")) {
          throw new ExpiredJob(reason)
        }
        throw new Error(reason)
      }
      return record(data, [key])[key]
    } finally {
      clearTimeout(timer)
      controller.abort() // Stop unread bytes on invalid headers or an oversized stream.
    }
  }
}

export class ErgonClient {
  #post: ReturnType<typeof connection>

  constructor(peer: Peer) {
    this.#post = connection(peer)
  }

  async connectedApps(): Promise<App[]> {
    const list = await this.#post("apps", {}, "apps")
    check(Array.isArray(list))
    const seen = new Set<string>()
    return list.map(raw => {
      const app = record(raw, ["appId", "tools"])
      const appId = identifier(app.appId)
      check(!seen.has(appId))
      seen.add(appId)
      return { appId, tools: parseTools(app.tools) }
    })
  }

  async listTools(): Promise<(Tool & { appId: string })[]> {
    return (await this.connectedApps()).flatMap(app => app.tools.map(tool => ({ ...tool, appId: app.appId })))
  }

  async callTyped<T extends Kind>(qualified: string, args: Arguments, outputType: T, readOnly?: true): Promise<Values[T]> {
    parseKind(outputType)
    const tool = (await this.listTools()).find(t => t.appId + "." + t.name === qualified)
    check(tool && (tool.outputType ?? "string") === outputType && (!readOnly || tool.effect === "read"))
    const text = await this.call(qualified, validateArgs(tool, args), readOnly, outputType)
    return decodeOutput(text, outputType)
  }

  async call(qualified: string, args: Arguments, readOnly?: true, outputType?: Kind): Promise<string> {
    check(typeof qualified === "string" && (readOnly === undefined || readOnly === true))
    const [appId, name, ...extra] = qualified.split(".")
    check(extra.length === 0)
    return validateValue(await this.#post("call", {
      appId: identifier(appId), name: identifier(name), arguments: argumentsFor(args), readOnly,
      outputType: outputType === undefined ? undefined : parseKind(outputType),
    }, "value"))
  }
}

export class ErgonProvider {
  #post: ReturnType<typeof connection>
  #app: App
  #run: Provider["run"]
  #approve: Provider["approve"]
  #session?: string
  #busy = false

  constructor(config: Provider) {
    this.#post = connection(config)
    this.#app = { appId: identifier(config.appId), tools: parseTools(config.tools) }
    this.#run = config.run
    this.#approve = config.approve
  }

  async register(): Promise<void> {
    check(!this.#busy)
    this.#busy = true
    try {
      this.#session = opaque(await this.#post("register", this.#app, "session"))
    } finally {
      this.#busy = false
    }
  }

  async poll(): Promise<boolean> {
    check(this.#session && !this.#busy)
    this.#busy = true
    try {
      const peer = { appId: this.#app.appId, session: this.#session }
      const raw = await this.#post("poll", peer, "job")
      if (raw === null) return false
      const job = record(raw, ["id", "caller", "name", "arguments"])
      const id = opaque(job.id)
      try {
        const result = await this.#execute(job, { ...peer, id })
        check(await this.#post("finish", { ...peer, id, ...result }, "ok") === true)
      } catch (error) {
        // An expired job is consumed. A stale session still requires re-registration.
        if (!(error instanceof ExpiredJob)) throw error
      }
      return true
    } finally {
      this.#busy = false
    }
  }

  async #execute(job: Record<string, unknown>, claim: object) {
    const tool = this.#app.tools.find(t => t.name === job.name)
    let args: Arguments
    try {
      const caller = identifier(job.caller)
      check(tool)
      args = validateArgs(tool, job.arguments)
      if (tool.effect === "approval" && await this.#approve?.(caller, tool.name, args) !== true) {
        return { ok: false, error: "denied" }
      }
    } catch {
      return { ok: false, error: "failed" }
    }
    // The user may have left the prompt open past expiry or revocation.
    if (tool.effect === "approval") check(await this.#post("claim", claim, "ok") === true)
    try {
      return { ok: true, value: encodeOutput(await this.#run(tool.name, args), tool.outputType) }
    } catch {
      return { ok: false, error: "failed" }
    }
  }
}
