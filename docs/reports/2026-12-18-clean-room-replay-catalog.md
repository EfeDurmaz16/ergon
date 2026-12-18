# Clean-room replay to a catalog call, 18 December 2026

A fresh agent with no context followed only `README.md` and `docs/quickstart.md` at integration
commit 368828f. Two runs: a copy of `Examples/Timesheet` (Swift package) and an unmodified Maccy
clone at 4f63376 (Xcode project). Fake `HOME`, no Codex login, no model turn, no app opened.

## Result

| | Timesheet (SwiftPM) | Maccy (Xcode) |
| --- | --- | --- |
| First call verified through Codex, docs only | yes, `1/1 verified` `[codex]` | yes, `1/1 verified` `[codex]` |
| Time to that call, machine time | about 290 s: install 268, add 1, build 15, verify 5 | 157 s after install: build 61, verify 20 |
| Time including reading, as the agent ran it | 7 min 19 s | 2 min 37 s more |
| Catalog entry configured and listed by `codex mcp list` | yes | reused, no client edit |
| Call through the catalog entry, docs only | no: the docs stop at "a new Codex session picks it up", which needs a login and a model turn | no, same reason |
| Call through the catalog, outside the docs | yes over stdio to `ergon catalog mcp`, and through an isolated `codex app-server` with a hand-written shim | yes, the same way |

A person reading at normal speed needs an estimated 15 to 20 minutes for the first run. The
quickstart says about 5.

## Manual steps

Timesheet: 13 commands to the first verified call (clone, install, PATH, version, copy, scan,
dry run, add, build, check, verify), 4 more for the catalog (register, list, allow, and a config
block typed by hand). Maccy: 7 commands (copy, scan, add, build, call, add with example, verify),
2 more for the catalog (register, allow).

Values the reader had to work out: the `PATH` line for a `--prefix` install, the catalog id of
their own app, which file the catalog block goes in, the absolute path of `ergon`, and the binary
path of an Xcode app for `ergon catalog register`.

## Friction, by owner

README and quickstart (integration session):

| Where | Problem |
| --- | --- |
| README, Current limits | "Xcode project apps need the manual package step. `ergon add` edits SwiftPM manifests only." is wrong: `ergon add` edited the project file |
| README, Install | "about 2.5 minutes": measured 268 s; the build also fetches XcodeProj and four more packages |
| README, Current limits | "One client at a time" contradicts the quickstart's "Several AI clients" and "Up to eight" |
| README, Use it from a client | no mention of the catalog, `ergon connect` or `ergon doctor` |
| quickstart, intro | "Expect about 5 minutes" does not hold |
| quickstart, Install | the `export PATH` line is wrong for a `--prefix` install |
| quickstart, One entry for every app | names no file and no way to find the `ergon` path; should say `ergon connect codex` |
| quickstart, One entry for every app | the example app `Pantry` exists nowhere; no binary path for an Xcode app |
| quickstart, One entry for every app | no way to check the catalog without a model; `ergon doctor` reports it and is not mentioned |
| quickstart, An Xcode app | `--ergon-path ~/src/ergon` does not match the `$ERGON` set earlier; no clone command for Maccy; fetching 11 packages is not mentioned |
| both | `$ERGON_CATALOG_DIR` is only in `--help` |

`ergon verify` (verify owner):

- It cannot check a catalog tool: the server runs with a temporary home and an empty catalog, and the message `Listed tools: ergon_apps.` does not say so.
- It waited 180 s with no output when `mcp --check` did not return.

CLI help (CLI owner): `ergon catalog --help` and `ergon verify --help` print the whole usage; no help per command.

`ergon add` (add owner): the real run prints the full diff again, over 200 lines on Maccy; `ergon scan .` on Maccy lists 479 candidates with no filter.

Xcode build (Xcode owner): `ergon build` registers `.build/xcode/Debug/Maccy.app` (bundle id `org.p0deje.Maccy.ergon-test`) with LaunchServices, outside the project folder's control.

## Fixed in this branch

- `ergon connect codex` saw the quickstart's hand-written `[mcp_servers.ergon-catalog]` block as someone else's and planned a second catalog entry. It now updates that entry under its own name.
- `ergon doctor` warned `dependency_local_path` on the documented happy path. It is now printed as ok with the `ergon upgrade` command for later, and is a warning only when the project has `.github/workflows/ergon.yml`, whose job cannot build from a local folder.

## Not covered

A call through the catalog in a real Codex session with a model turn. No write, no approval sheet,
no app launch: those need a person.
