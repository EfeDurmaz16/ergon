# Clean-room replay with `ergon init`

19 December 2026. The same two apps as the [replay of 18 December](2026-12-18-clean-room-replay-catalog.md):
Timesheet (SwiftPM, from `Examples/`) and Maccy (Xcode project, clone at 4f63376). Fresh clone of
the branch, installed with `scripts/install.sh --prefix`. Fake `HOME`, `ERGON_CATALOG_DIR` and
`ERGON_RECEIPTS_DIR` in a scratch folder, `ERGON_CATALOG_REGISTER=0`, no Codex login, no model
turn, no app opened. No process was left running, and the real catalog folder was not touched.

## Result

| | 18 December | 19 December |
| --- | --- | --- |
| Timesheet, commands after install to the first call verified through Codex | 9 (PATH, version, copy, scan, dry run, add, build, check, verify) | 1: `ergon init --yes --ergon-path <checkout>` |
| Timesheet, commands more for the catalog | 4, one a config block typed by hand | 0: the same command registers, allows and verifies `timesheet__projects` |
| Maccy, commands to the first call verified through Codex | 7 | 1: `ergon init --yes --ergon-path <checkout> --pick 'shortened={...}'` |
| Maccy, commands more for the catalog | 2 | 0 |
| Left for the developer | the client config | `ergon connect codex`, printed at the end |
| Install | 268 s | 256 s |
| Timesheet, machine time after install | about 21 s for add, build and verify, with the commands typed one by one | 192 s as first run, 17 s after the fix below |
| Maccy, machine time after install | 157 s | 110 s |

Both runs end with `1/1 verified` `[codex]` and then `1/1 verified` `[direct]` through
`ergon catalog mcp`. `ergon doctor` on the Timesheet copy afterwards: "Everything checked is fine."

## What the first run showed

Timesheet took 192 s because `--yes` picked `Timesheet.defaultURL` first. Its answer is a path in
the home folder, which differs in every isolated home, so the command took it back out, picked
`projects()` and built a second time (36 s, then 79 s). `--yes` now tries a function that returns
`URL`, `Date` or `UUID` last. Run again from a fresh copy: `projects()` is picked first, one build,
17 s to "Done". That second run had a warm compiler cache; the one cold build in the first run was
36 s.

## Not covered

- A model turn, a write with its approval sheet, Claude Desktop, a hosted CI runner.
- `ergon init` without `--ergon-path` (the repository dependency at `main`): the branch is not on
  `main` yet, so that path was not run.
- Maccy without `--pick`: the developer named the function and its arguments.

## Second replay, with a write and the sample app

Same rules as above: a fresh clone of the branch (37368ae), `scripts/install.sh` into a scratch
prefix, a fake `HOME`, the catalog and the receipts in scratch folders, `ERGON_CATALOG_REGISTER=0`.
No app window was opened and no write was run.

| Step | Command | Time | Result |
|---|---|---|---|
| Install | `PREFIX=... ./scripts/install.sh` | 5 min 27 s | `ergon 0.1.0` |
| Timesheet | `ergon init --yes --ergon-path ../ergon` | 25 s | `projects` verified through Codex, then through the catalog |
| Sample app and a write | `ergon init --example --yes --write 1 --ergon-path ...` | 30 s | Pantry written, `items` verified through Codex, `add` listed as a write and refused with `app_not_running`, `pantry__items` verified through the catalog |
| Doctor in Pantry | `ergon doctor` | | 0 failures, 1 warning |

The times are with a warm SwiftPM cache on this Mac; the first run of the day was 192 s.

Sandbox and signing states, on the `Sandboxed` fixture built Release and signed ad hoc with its
entitlements: `ergon doctor --binary` reported the container receipts, `sandbox_catalog_register`,
`get_task_allow` and `no_timestamp`. Signed again without entitlements it reported
`entitlements_dropped` and `hardened_runtime_off`. A Codex entry wrapping it in `sandbox-exec`
reported `nested_sandbox_client`. Two bugs came out of this run and are fixed: the container was
named under `$HOME` instead of the account's home, and a wrapped binary spelled `/private/tmp/...`
was not matched against `/tmp/...`.

Still not proven: the approval sheet in an open app, a model turn through the catalog, Claude
Desktop itself, and `ergon init` with the default repository dependency.
