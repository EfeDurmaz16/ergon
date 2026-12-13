const byId = id => document.getElementById(id)
const form = byId("search")
const input = byId("query")
const run = byId("run")
const retry = byId("retry")
const catalog = byId("catalog")
const error = byId("error")
const response = byId("response")
const copyResponse = document.querySelector('[data-copy="response"]')

function showResponse(text, timing = "", received = false) {
  response.textContent = text
  response.toggleAttribute("data-result", received)
  copyResponse.hidden = !received
  byId("timing").textContent = timing
}

function preview() {
  input.removeAttribute("aria-invalid")
  error.textContent = ""
  byId("request").textContent = JSON.stringify({ query: input.value.trim() }, null, 2)
  showResponse("Run a search to see the response.")
}

async function discover() {
  retry.hidden = true
  run.disabled = true
  catalog.textContent = "Checking Books…"
  catalog.removeAttribute("data-ready")
  try {
    const res = await fetch("/api/catalog", { cache: "no-store", redirect: "error", signal: AbortSignal.timeout(8000) })
    if (!res.ok) throw new Error()
    const { apps } = await res.json()
    const books = apps.find(app => app.appId === "books")
    const tool = books?.tools.find(t => t.name === "searchBooks")
    if (tool?.effect !== "read" || tool.inputSchema.properties.query?.type !== "string") throw new Error()
    catalog.textContent = "Books connected"
    catalog.toggleAttribute("data-ready", true)
    run.disabled = false
  } catch {
    catalog.textContent = "Books unavailable"
    retry.hidden = false
  }
}

let revision = 0
async function refreshStats() {
  const version = ++revision
  const stats = byId("stats")
  try {
    const res = await fetch("/api/stats", { cache: "no-store", redirect: "error", signal: AbortSignal.timeout(5000) })
    if (!res.ok) throw new Error()
    const { calls, successes, failures, lastMs } = await res.json()
    if (![calls, successes, failures].every(n => Number.isSafeInteger(n) && n >= 0)) throw new Error()
    if (version !== revision) return
    const last = Number.isFinite(lastMs) ? " · Last call " + lastMs.toFixed(1) + " ms" : ""
    stats.textContent = calls ? `Local activity · ${calls} ${calls === 1 ? "call" : "calls"} · ${successes} successful · ${failures} failed${last}` : "Local activity · No calls yet"
  } catch {
    if (version === revision) stats.textContent = "Local activity unavailable"
  }
}

form?.addEventListener("submit", async event => {
  event.preventDefault()
  if (run.disabled) return
  preview()
  if (!input.value.trim()) {
    error.textContent = "Enter a title keyword."
    input.setAttribute("aria-invalid", "true")
    input.focus()
    return
  }
  input.readOnly = true
  run.disabled = true
  run.textContent = "Searching…"
  showResponse("Waiting for Books…")
  try {
    const res = await fetch("/api/search", {
      method: "POST", headers: { "Content-Type": "application/json", "X-Ergon-Demo": "1" },
      body: byId("request").textContent, redirect: "error", signal: AbortSignal.timeout(50000),
    })
    const data = await res.json()
    if (res.ok && (typeof data.value !== "string" || !Number.isFinite(data.elapsedMs))) throw new Error()
    const duration = res.ok ? " · " + data.elapsedMs.toFixed(1) + " ms" : ""
    showResponse(JSON.stringify(data, null, 2), res.status + duration, true)
    if (!res.ok) error.textContent = "Search failed. Check the response and try again."
  } catch {
    showResponse("No valid response received.")
    error.textContent = "Check your local gateway and try again."
  } finally {
    input.readOnly = false
    run.disabled = false
    run.textContent = "Run search"
    refreshStats()
  }
})

for (const button of document.querySelectorAll("[data-copy]")) {
  button.addEventListener("click", async () => {
    const block = byId(button.dataset.copy)
    const feedback = byId("copied")
    try {
      await navigator.clipboard.writeText(block.textContent)
      feedback.textContent = button.getAttribute("aria-label") + " succeeded."
      button.textContent = "Copied"
    } catch {
      const range = document.createRange()
      range.selectNodeContents(block)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      feedback.textContent = "Clipboard unavailable. Copy the selected text manually."
      button.textContent = "Selected"
    }
    setTimeout(() => { button.textContent = "Copy" }, 1800)
  })
}

if (form) {
  retry.addEventListener("click", discover)
  input.addEventListener("input", preview)
  preview()
  discover()
  refreshStats()
}
