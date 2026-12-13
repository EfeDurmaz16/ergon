import { readFileSync } from "node:fs"
import { isDeepStrictEqual } from "node:util"

function check(value: unknown): asserts value {
  if (!value) throw new Error("Invalid or conflicting pilot snapshots")
}

function whole(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0
}

type Snapshot = { minutes: number | null; daysObserved: number; repeatDay: number | null; blocker: string; hostedTrial: boolean }
const blockers = ["none", "deployment", "auth", "operations", "other"]

export function summarize(input: unknown) {
  check(Array.isArray(input))
  const counts = { independentApps: 0, activated: 0, withinFiveMinutes: 0,
    observedThroughDay14: 0, returnedDays7To14: 0, blockers: Object.fromEntries(blockers.map(b => [b, 0])),
    willingToTryHosted: 0, willingWithHostingBlocker: 0 }
  const seen = new Map<string, Snapshot>()
  const withdrawn = new Set<string>()
  for (const row of input as unknown[]) {
    check(row && typeof row === "object" && !Array.isArray(row))
    const { app, source, consent, minutes, daysObserved, repeatDay, blocker, hostedTrial } = row as Record<string, unknown>
    check(typeof app === "string" && /^[0-9a-f]{32}$/.test(app))
    check(source === "independent" || source === "fixture")
    check(typeof consent === "boolean")
    if (!consent) {
      check(Object.keys(row).length === 3)
      if (source === "independent") withdrawn.add(app)
      continue
    }
    check(Object.keys(row).length === 8)
    check(minutes === null || whole(minutes))
    check(whole(daysObserved) && (minutes !== null || daysObserved === 0))
    check(repeatDay === null || (whole(repeatDay) && repeatDay >= 7 && repeatDay <= 14 && repeatDay <= daysObserved))
    check(typeof blocker === "string" && blockers.includes(blocker) && typeof hostedTrial === "boolean")
    if (source === "fixture") continue
    const snapshot = { minutes, daysObserved, repeatDay, blocker, hostedTrial }
    check(!seen.has(app) || isDeepStrictEqual(seen.get(app), snapshot))
    seen.set(app, snapshot)
  }
  for (const [app, snapshot] of seen) {
    if (withdrawn.has(app)) continue
    const { minutes, daysObserved, repeatDay, blocker, hostedTrial } = snapshot
    counts.independentApps++
    counts.blockers[blocker]++
    if (hostedTrial) {
      counts.willingToTryHosted++
      if (blocker === "deployment" || blocker === "operations") counts.willingWithHostingBlocker++
    }
    if (minutes === null) continue
    counts.activated++
    if (minutes <= 5) counts.withinFiveMinutes++
    if (daysObserved < 14) continue
    counts.observedThroughDay14++
    if (repeatDay !== null) counts.returnedDays7To14++
  }
  return counts
}

if (import.meta.main) {
  try {
    const json = readFileSync(0, "utf8").trim()
    console.log(JSON.stringify(summarize(json ? JSON.parse(json) : []), null, 2))
  } catch {
    console.error("Invalid pilot data. Check fields, consent and duplicate snapshots.")
    process.exitCode = 1
  }
}
