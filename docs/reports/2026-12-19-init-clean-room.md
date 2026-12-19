# `ergon init` from an empty folder, timed

Date: 2026-12-19. Branch `claude/project-thread-wlv30c` with integration tip `5d314d5` merged in.
Mac: Apple silicon, macOS 27.2, Swift 6.4.4, Codex CLI 0.172.0 (subscription login, no API key).
The Mac was busy the whole time: load average 30 to 47. An idle Mac will be faster; that was not measured.

Everything ran under a new home folder in a scratch directory, with `ERGON_CATALOG_DIR`,
`ERGON_RECEIPTS_DIR` and `TMPDIR` in it and `ERGON_CATALOG_REGISTER=0`. No real client config, catalog
or receipt folder was read or written. One thing was not isolated, found afterwards: `TMPDIR` does
not move the live socket on this macOS (`NSTemporaryDirectory()` ignored it), so the stand-in app
listened at `ergon-501/Pantry.sock` in the real per-user temporary folder for the seconds it ran.
The socket file it left was removed. Only `ERGON_SOCKET_DIR` moves that folder; a later run with
it set put the socket in the scratch directory and verified the same way. The `ergon` binary was already built; installing it is
measured in [2026-12-19-install-time.md](2026-12-19-install-time.md) (99 s).

## What was run

```sh
mkdir work && cd work
ergon init --example --yes --ergon-path <ergon checkout>
```

`--example` writes Pantry, a small SwiftUI app with no Ergon in it, and goes on from there.

## Time to each point

| Point reached | Time from the start | What took the time |
|---|---|---|
| Sample written, scanned, read picked, files added | under 1 s | |
| App built | 30 s | the first build of the app with the Ergon package: 29 s |
| First call answered and recorded as the example | 31 s | |
| Verified through Codex (the first verified call) | about 41 s | Codex startup 9.0 s, tool list 99 ms |
| Registered, allowed, verified through the catalog: done | 43 s | catalog check 0.4 s |
| A write added, built, checked closed (second `ergon init --write add --yes`) | 23 s more | build 2 s; the rest is scan, the closed check and the catalog check |
| `ergon verify --live`, read answered by the running app, through Codex | 4 s | Codex startup 2.0 s, warm |
| `ergon verify --live --direct` | under 1 s | |

From an empty folder to a verified call: 43 s, one command, no question asked with `--yes`.
From there to a verified read from the running app: one more command to add the write, opening the
app, and `ergon verify --live`: 27 s of machine time.

## Where a developer has to stop and think

Without `--yes`, `ergon init` asks six things. Each is a place to stop:

| # | Question | What the developer has to know |
|---|---|---|
| 1 | which candidate to add (a number from the list) | which function is safe and useful as a first read |
| 2 | `read or write? [r/w]` | whether the function changes anything |
| 3 | `Tool name [items]:` | nothing; Enter takes the default |
| 4 | `Is that the right answer? It becomes this tool's example` | what the function should return for the generated arguments |
| 5 | `Add one? A number, or Enter for none` (a write) | whether to expose a write now; Enter skips |
| 6 | `Let AI clients on this Mac call Pantry's reads through the one ergon entry? [Y/n]` | that this allows every client, not one |

And outside the questions:

7. After "Done" there is still one command, `ergon connect <client>`, and then a new client session.
   The developer has to pick the client.
8. `ergon verify --live` on an app that has only reads does nothing useful: such an app has no
   live server, because its reads answer without the running app. Found in this replay. Before the
   fix it said "Pantry is not open" even with the app open. It now says that the app has no live
   server and that plain `ergon verify` already checks all of it.
9. To see a read answered by the running app, the developer has to add a write (or mark a read
   `needsApp`), rebuild, open the app by hand and run `ergon verify --live`. `ergon init` ends
   before that and does not open the app.
10. The write is only checked closed. To see the approval sheet the developer must first record an
    example (`ergon add ... --write --example ... --expect ...`), a command `init` prints with a
    placeholder for the expected value that they have to fill in.
11. A SwiftPM app is not an app bundle, so "open it" means `swift run` or the binary's path. The
    hint prints the binary's path.

## What this does not prove

- The live read here was answered by a stand-in for the open app: the same binary and the same
  generated live server, started with no window (activation policy `prohibited`, launch
  notification posted by hand), so that nothing appeared on screen. A person opening the app
  normally was not timed. The sandboxed, signed fixture was opened as a real hidden app in
  `scripts/sandbox-check.sh --gui` and verified with `--live --direct`.
- Pantry is the smallest case. A real app's first build and scan take longer; see the
  compatibility sweep report for ten large apps.
- An Xcode project was not replayed here.
- The interactive run was driven by piped answers, not by a person, so no thinking time is in it.
