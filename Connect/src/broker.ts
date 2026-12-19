import { createHash, randomBytes } from "node:crypto"
import { isDeepStrictEqual } from "node:util"
import { decodeOutput, parseKind, parseTools, validateArgs, type App, type Arguments, type Tool } from "./sdk.ts"

export type Policy = {
  providers: (App & { token: string })[]
  clients: { name: string; token: string; allow: string[] }[]
}

export class Fault extends Error {
  status: number
  constructor(status: number, code: string) {
    super(code)
    this.status = status
  }
}

export function requireValid(value: unknown): asserts value {
  if (!value) throw new Fault(400, "invalid")
}

function fields(value: unknown, ...keys: string[]): asserts value is Record<string, unknown> {
  requireValid(value && typeof value === "object" && !Array.isArray(value)
    && Object.keys(value).length === keys.length && keys.every(k => Object.hasOwn(value, k)))
}

type Client = { role: "client"; name: string; allow: Set<string> }
type Provider = { role: "provider"; name: string; tools: Tool[] }
type Job = {
  id: string; name: string; caller: string; arguments: Arguments
}
type Pending = {
  job: Job
  tool: Tool
  stage: "queued" | "delivered" | "claimed"
  deadline: number
  end: (result: string | Fault) => void
}
type Active = { session: string; tools: Tool[]; seen: number; pending?: Pending }

const nonce = () => randomBytes(24).toString("hex")
const digest = (input: string) => createHash("sha256").update(input).digest("hex")
const invalidSession = () => new Fault(409, "stale")
const timedOut = () => new Fault(504, "timeout")

export class Broker {
  #peers = new Map<string, Provider | Client>()
  #active = new Map<string, Active>()
  #timeout: number
  #history: { entry: string; hash: string }[] = []

  constructor(policy: Policy, timeout = 45000) {
    requireValid(Number.isSafeInteger(timeout) && timeout > 0 && timeout <= 45000)
    this.#timeout = timeout
    const names = new Set<string>()
    const tools = new Set<string>()
    const add = (token: string, peer: Client | Provider) => {
      requireValid(typeof token === "string" && /^[a-zA-Z0-9]{32,256}$/.test(token))
      requireValid(typeof peer.name === "string" && /^[a-zA-Z][a-zA-Z0-9_]{0,31}$/.test(peer.name)
        && !Object.hasOwn(Object.prototype, peer.name))
      requireValid(!names.has(peer.name) && !this.#peers.has(digest(token)))
      names.add(peer.name)
      this.#peers.set(digest(token), peer)
    }
    for (const p of policy.providers) {
      const allowed = parseTools(p.tools)
      add(p.token, { role: "provider", name: p.appId, tools: allowed })
      for (const tool of allowed) tools.add(p.appId + "." + tool.name)
    }
    for (const c of policy.clients) {
      requireValid(Array.isArray(c.allow) && c.allow.length && c.allow.every(id => tools.has(id)))
      add(c.token, { role: "client", name: c.name, allow: new Set(c.allow) })
    }
  }

  // Keep a bounded, hash-linked trace. Export the head separately for tamper detection.
  #record(actor: string, event: string, target: string, id?: string) {
    const previous = this.#history.at(-1)?.hash ?? ""
    const entry = JSON.stringify({ previous, at: Date.now(), actor, event, target, id })
    this.#history.push({ entry, hash: digest(entry) })
    if (this.#history.length > 256) this.#history.shift()
  }

  history() { return structuredClone(this.#history) }

  revoke(name: string) {
    for (const [key, peer] of this.#peers) {
      if (peer.name === name) this.#peers.delete(key)
    }
    for (const [appId, state] of this.#active) {
      if (appId === name || state.pending?.job.caller === name) {
        state.pending?.end(new Fault(403, "revoked"))
      }
    }
    this.#active.delete(name)
    this.#record("operator", "revoked", name)
  }

  close() {
    for (const state of this.#active.values()) state.pending?.end(new Fault(503, "offline"))
    this.#active.clear()
    this.#peers.clear()
  }

  authenticate(header?: string) {
    const peer = header?.startsWith("Bearer ") && this.#peers.get(digest(header.slice(7)))
    if (!peer) throw new Fault(401, "unauthorized")
    return peer
  }

  #online(state: Active) { return performance.now() - state.seen < 8000 }

  client(peer: Client, signal: AbortSignal) {
    const check = () => {
      if (signal.aborted || !Array.from(this.#peers.values()).includes(peer)) throw new Fault(403, "revoked")
    }
    return {
      connectedApps: async (): Promise<App[]> => {
        check()
        const apps: App[] = []
        for (const [appId, state] of this.#active) {
          if (!this.#online(state)) continue
          const tools = state.tools.filter(t => peer.allow.has(appId + "." + t.name))
          if (tools.length) apps.push({ appId, tools: structuredClone(tools) })
        }
        return apps
      },
      call: async (qualified: string, args: Arguments, readOnly?: true, outputType?: Tool["outputType"]): Promise<string> => {
        check()
        if (!peer.allow.has(qualified)) throw new Fault(403, "forbidden")
        const [appId, name] = qualified.split(".")
        const state = this.#active.get(appId)
        const tool = state?.tools.find(t => t.name === name)
        if (!state || !tool || !this.#online(state)) throw new Fault(503, "offline")
        if (readOnly && tool.effect !== "read") throw new Fault(403, "forbidden")
        if (outputType !== undefined && outputType !== (tool.outputType ?? "string")) throw new Fault(409, "output_type")
        const job = { id: nonce(), name, caller: peer.name, arguments: validateArgs(tool, args) }
        // No durable queue or retry. An ambiguous write must be reconciled by the caller.
        if (state.pending) throw new Fault(409, "busy")
        return new Promise((resolve, reject) => {
          const abort = () => end(new Fault(409, "disconnected"))
          const timer = setTimeout(() => end(timedOut()), this.#timeout)
          const end = (result: string | Fault) => {
            if (state.pending?.job !== job) return
            clearTimeout(timer)
            signal.removeEventListener("abort", abort)
            delete state.pending
            this.#record(peer.name, result instanceof Fault ? result.message : "success", qualified, job.id)
            if (result instanceof Fault) reject(result)
            else resolve(result)
          }
          state.pending = { job, stage: "queued", deadline: performance.now() + this.#timeout, tool, end }
          this.#record(peer.name, "queued", qualified, job.id)
          signal.addEventListener("abort", abort, { once: true })
        })
      },
    }
  }

  provider(peer: Provider, path: string, body: Record<string, unknown>) {
    if (body.appId !== peer.name) throw new Fault(403, "forbidden")
    const state = this.#active.get(peer.name)
    if (path === "/v1/register") {
      fields(body, "appId", "tools")
      const tools = parseTools(body.tools).map(tool => {
        const allowed = peer.tools.find(t => t.name === tool.name)
        if (!allowed || allowed.effect !== tool.effect
            || (allowed.outputType ?? "string") !== (tool.outputType ?? "string")
            || !isDeepStrictEqual(tool.inputSchema, allowed.inputSchema)) {
          throw new Fault(403, "forbidden")
        }
        return allowed // Only operator-reviewed descriptions are shown to models.
      })
      state?.pending?.end(invalidSession())
      const session = nonce()
      this.#active.set(peer.name, { session, tools, seen: performance.now() })
      this.#record(peer.name, "registered", peer.name)
      return { session }
    }
    if (!state || body.session !== state.session) throw invalidSession()
    if (state.pending && performance.now() >= state.pending.deadline) state.pending.end(timedOut())
    const pending = state.pending
    if (path === "/v1/poll") {
      fields(body, "appId", "session")
      state.seen = performance.now()
      if (!pending || pending.stage !== "queued") return { job: null }
      pending.stage = "delivered"
      return { job: pending.job }
    }
    if (!pending || pending.job.id !== body.id) throw new Fault(409, "expired")
    if (pending.stage === "queued") throw invalidSession()
    if (path === "/v1/claim") {
      fields(body, "appId", "session", "id")
      if (pending.stage !== "delivered" || pending.tool.effect !== "approval") throw invalidSession()
      pending.stage = "claimed"
      this.#record(peer.name, "claimed", pending.job.name, pending.job.id)
    } else if (path === "/v1/finish") {
      if (body.ok === true) {
        fields(body, "appId", "session", "id", "ok", "value")
        if (pending.tool.effect === "approval" && pending.stage !== "claimed") throw invalidSession()
        try {
          requireValid(typeof body.value === "string")
          decodeOutput(body.value, pending.tool.outputType ?? "string")
          pending.end(body.value)
        } catch {
          pending.end(new Fault(502, "failed"))
          throw new Fault(400, "invalid")
        }
      } else {
        fields(body, "appId", "session", "id", "ok", "error")
        requireValid(body.ok === false && (body.error === "denied" || body.error === "failed"))
        requireValid(body.error !== "denied" || pending.stage !== "claimed")
        pending.end(body.error === "denied" ? new Fault(403, "denied") : new Fault(502, "failed"))
      }
    } else throw new Fault(404, "unknown")
    return { ok: true }
  }
}

export function parseCall(value: Record<string, unknown>) {
  const keys = ["appId", "name", "arguments"]
  if (Object.hasOwn(value, "readOnly")) {
    requireValid(value.readOnly === true)
    keys.push("readOnly")
  }
  const outputType = Object.hasOwn(value, "outputType") ? parseKind(value.outputType) : undefined
  if (outputType) keys.push("outputType")
  fields(value, ...keys)
  requireValid(typeof value.appId === "string" && typeof value.name === "string")
  return { qualified: value.appId + "." + value.name, args: value.arguments as Arguments, outputType,
    readOnly: value.readOnly === true ? true as const : undefined }
}
