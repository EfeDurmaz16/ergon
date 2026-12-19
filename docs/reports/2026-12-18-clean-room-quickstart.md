# Clean-room quickstart replay, 2026-12-18

Goal: act as a developer who has never seen Ergon, use only the written docs at `f5c4a33`, and take a Swift Mac app with no Ergon code to a typed result verified through Codex.

Setup: fresh worktree at `f5c4a33`. App: `Pantry`, a new SwiftPM executable written for this run (a `@MainActor` store with a `shared` singleton, one method, one computed property, one free function, one mutating method). A fresh copy of `Examples/Timesheet` was used as a second, `@main`-style app. Codex CLI 0.172.0 with subscription login, no API key. `~/.codex/config.toml` and `auth.json` were hashed before and after: unchanged. Claude Desktop was not launched.

The raw transcript, with every command and its output, is in [2026-12-18-clean-room-transcript.md](2026-12-18-clean-room-transcript.md).

## Result

First verified typed result through Codex at 06:30:05 UTC: `expiringSoon {"days":3}` returned `["spinach","milk"]`, compared by type and value.

| Interval | Time |
| --- | --- |
| Start of run to first verified call | 2 min 22 s |
| First `ergon` command to first verified call | 1 min 34 s |
| Machine time inside that (builds, scan, add, check, verify) | 23 s |
| Hand-written Swift in the app | 0 lines |

The run was done by an agent, so reading time is short. A person reading the same docs would spend most of their time on gap 1 below.

## Steps

| Step | Command | Time | Result |
| --- | --- | --- | --- |
| Build CLI | `swift build --package-path Tools --product ergon` (guessed) | 15.5 s | ok |
| Scan | `ergon scan .` | 0.05 s | 4 bindable candidates, receiver `Pantry.shared` found |
| Add (first try) | `ergon add 'Pantry.expiringSoon(withinDays:)' ...` | 0.03 s | failed: no candidate with that id |
| Add | `ergon add 'Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)' --read --ergon-path ... --example ... --expect ...` | 0.04 s | 4 files written |
| Build app | `swift build` | 4.2 s cold | ok, macOS 14 app target accepted |
| Check | `.build/debug/Pantry mcp --check` | 0.22 s | `expiringSoon	read` |
| Verify | `ergon verify` | 3.4 s | 1/1 verified via Codex app-server |

Extra checks after the first success: a computed property, a free function and a `Double` argument all verified. `--repeat 10 --json` reported startup 497 ms, first call 1.8 ms, warm p50 0.76 ms. A string expectation against an integer result failed with a clear type message. Re-running the same `add` printed "No changes". The app still runs normally without `mcp`. Timesheet (`@main` SwiftUI entry) needed no hand edits either.

A second replay used only the new [docs/quickstart.md](../quickstart.md), verbatim, on a clean clone of Pantry: scan, add, build, check and verify all passed on the first try.

## Gaps, ordered by time cost

1. **The `ergon` CLI has no written docs.** No Markdown file at `f5c4a33` mentions `ergon scan`, `ergon add`, `ergon verify` or `mcp --check`, and `Tools/` has no README. The README's Codex section leads to the Node starter instead. A doc-only newcomer cannot find the Swift path at all; I found it by listing `Tools/Sources`. Fixed in this branch: [docs/quickstart.md](../quickstart.md) and a README section.
2. **`scan` text output does not print the candidate id.** It prints `Pantry.expiringSoon(withinDays:)`, which `add` rejects. The real id `Sources/Pantry/Pantry.swift#Pantry.expiringSoon(withinDays:)` is only in `--json`. Doc fixed; the tool fix is to print the id in the text output, or accept the symbol when it is unique.
3. **No way to see a tool's real output before writing `--expect`.** `verify` says "Nothing to verify" without an example. Workaround: `verify --direct --expected 'null'` and read the failure. Documented; a `--record` flag or `mcp --call <tool> <json>` would remove the trick.
4. **Writes break `verify`.** `add --write` accepts `--example` and `--expect`, but `verify` then fails the write (`must set readOnlyHint`) and exits 1 for the whole run. `add` should reject an example on a write, or `verify` should skip writes and say so. Documented.
5. **No install step for `ergon`.** `add` prints `Next: ergon verify`, but nothing puts `ergon` on `PATH`. Documented with an `export PATH` line.
6. **`--help` is global only.** `ergon add --help` prints the full usage, with no per-flag explanation (for example that `--ergon-path` is only needed once).
7. **Client snippets look like a required step.** `add` prints Codex and Claude Desktop config entries right after `Next:`. A newcomer may paste them into their real config before `verify`, which does not need them. Documented.
8. **Signature drift is silent until `generate`.** After adding a defaulted parameter to a selected function, `swift build` and `verify` still pass on the stale binding. `generate` then refuses because the id changed, and the only remedy is `remove` and `add`. `verify` could warn when the `ergon.json` snapshot no longer matches the source.
9. **Small wording issues.** The type error says `got array array of 2`. JSON timings use `warmP50Ms`, while `Connect/first-call.md` documents `warmMedianMs`.

## What worked without help

- Receiver discovery through `static let shared` on a `@MainActor` class, and the generated `@MainActor` closure.
- `--dry-run` diffs for every file, including `Package.swift` and the entry file.
- Idempotent `add`, and example-only changes that touch only `ergon.json`.
- Clear type-and-value comparison in `verify`.
- The isolated Codex app-server: no API key, no model turn, no change to the real Codex config.
