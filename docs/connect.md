# Connect a client: `ergon doctor`, `ergon connect`, `ergon bundle`

Three commands take a built app to a first call from an AI client. None of them starts a client, and `connect` is the only one that writes outside your project.

## `ergon init`

One command from a project folder to a verified call. It scans, shows the most likely functions
first, adds the ones you pick, builds, makes one real call and shows you the answer, records it as
the example, verifies through Codex, registers the app in the catalog and asks before it allows
its reads. It ends with the one command left, `ergon connect <client>`, which it never runs.

```sh
ergon init                                   # asks at each choice
ergon init --yes                             # picks reads that need no guessing; says what it picked
ergon init --yes --pick 'invoiceTotal={"project":"Acme","hourlyRate":120}'
ergon init --dry-run                         # the scan and the picks, nothing written
```

`--pick` takes a number from the list, an id, or a name, with optional arguments for the first
call as JSON, and repeats. A first call whose answer differs between two runs is refused as an
example, because `ergon verify` could never match it. `--no-catalog` stops after verify. Running
it again on a project that already has tools keeps them and goes on from where it stopped.

`--yes` runs a first call with nobody watching, so it picks only a function that plainly reads
the app's own data. It leaves alone a candidate with a sign of changing something, one that runs
on a live object, one that belongs to a type that drives the app or the system (a delegate,
controller, manager, window, hotkey and the like), one whose signature uses AppKit or system
types, and one whose file reaches AppKit, Accessibility, other apps, the network or a system
service. When none is left it stops and says so, with nothing added or run. Whoever picked it,
init never makes a new delegate, controller or manager to call a function on. The app's build
output goes to `.build/ergon-build.log`; init prints one line when it works and the errors when
it does not.

Without `--ergon-path` the app depends on the Ergon repository at `main`. It works for a Swift
package and for an Xcode project.

After the reads verify, it offers one write: the functions you marked with
`// @ErgonAction(.write)` first, then the ones the scan thinks change something. It explains the
approval sheet before it adds anything. `--write <number or name>` names the write without the
question; `--yes` never picks one, and `--no-write` skips the step. The flags default to what
`ergon scan` prints for that function: `--receiver current` for a member of a live document or
view, and with it `--context selection`, which pins the write to the document and selection the
sheet showed. `--receiver` and `--context` on the command line change them. The write is then
checked with the app closed (it is listed as a write, and refused); no write is run. If the build
fails with the write in it, the write is taken back out and the verified read stays.

No project at hand:

```sh
ergon init --example          # writes ./Pantry, a small Mac app, then goes on as above
ergon init --example --yes --write 1
```

Pantry is a Swift package with two reads and one marked write, and no Ergon code until init adds
it. Measured from an empty folder to a verified read, a checked write and a catalog call: 48 s.
`ergon remove --all` takes Ergon back out of it.

## `ergon doctor`

Run it in the app's project folder when something does not work. It changes nothing.

```console
$ ergon doctor
ok    swift            Apple Swift version 6.4.4
ok    ergon            ergon 0.1.0 at /opt/homebrew/bin/ergon
ok    project          Swift package in /Users/me/Timesheet
ok    ergon.json       Timesheet: 1 read(s), 0 write(s)
ok    generated files  Match ergon.json and the current sources.
FAIL  built app        No executable at /Users/me/Timesheet/.build/debug/Timesheet.  [app_not_built]
                       Fix: swift build --package-path /Users/me/Timesheet
warn  catalog          Timesheet is not in the catalog, so the single `ergon` entry does not serve it.  [catalog_not_registered]
                       Fix: ergon catalog register /Users/me/Timesheet/.build/debug/Timesheet
skip  Cursor           Not found on this Mac.  [client_not_installed]
```

It exits 1 when a check fails, 0 otherwise. `--json` prints the same findings as an array of `{id, status, subject, detail, fix}`. For an Xcode app pass `--binary <App.app>/Contents/MacOS/<App>`, because a build folder cannot be guessed.

Every state has a name. `FAIL` means a tool call would fail. `warn` means it works but something you probably want is not set up.

| Name | Status | Meaning |
|---|---|---|
| `swift_missing` | FAIL | `swift --version` does not answer |
| `ergon_in_build_folder` | warn | this `ergon` runs from `.build`, so a client entry would break at the next clean |
| `no_project` | FAIL | no `Package.swift` or `.xcodeproj` in the folder |
| `no_manifest` | warn | no `ergon.json` yet |
| `manifest_invalid` | FAIL | `ergon.json` cannot be read |
| `read_with_effect` | warn | a read's function shows signs of changing something that nobody accepted with `--accept-effect` |
| `deployment_below_pane` | warn | the app deploys below macOS 14: ErgonMCP runs there, but the access pane needs macOS 14 and must be shown inside `if #available(macOS 14, *)`. macOS 13 support was built and verified on macOS 27.2 only |
| `socket_stale` | warn | the app's socket file is there but nothing listens on it: the app quit without removing it, and is not open |
| `live_app_other_build` | warn | an app listens at this app's socket path, but its executable is not this project's build (another copy of the app is open) |
| `build_cache_in_project` | warn | an older Ergon build of an Xcode app is still in `.build/xcode` inside the project; builds now go to the cache folder doctor names |
| `build_blocked` | warn | something on this Mac would stop `ergon build` before it starts: Pods not installed, a script tool not on PATH, a missing Carthage or binary framework, a submodule not checked out |
| `generated_stale` | FAIL | generated files do not match `ergon.json` and the sources |
| `generated_refused` | FAIL | a generated file was edited by hand, or a selected function changed |
| `xcode_project_missing` | FAIL | the `.xcodeproj` named in `ergon.json` has no `project.pbxproj` |
| `xcode_target_missing` | FAIL | the project has no app target with the name in `ergon.json` |
| `xcode_not_linked` | FAIL | the app target does not link ErgonMCP (`ergon generate` puts it back) |
| `app_binary_unknown` | skip | Xcode folder that ergon does not edit, and no `--binary` |
| `app_not_built` | FAIL | no executable where the build should be |
| `mcp_check_timeout` | FAIL | `<App> mcp --check` did not finish in 20 seconds and was killed |
| `mcp_check_failed` | FAIL | `<App> mcp --check` exited with an error |
| `hook_missing` | FAIL or warn | a check (FAIL) or preview (warn) that `ergon.json` asks for is not in the app |
| `tools_mismatch` | FAIL | the built app is older than `ergon.json` |
| `socket_folder_unsafe` | FAIL | the live socket folder is not a mode 700 folder you own |
| `app_not_running` | warn | the app has writes and is not open, so writes are refused |
| `catalog_unreadable` | FAIL | `allowed.json` cannot be read |
| `catalog_entry_invalid` | warn | a file in the catalog is not a usable entry |
| `catalog_empty` | warn | no app has registered (shown outside a project) |
| `catalog_not_registered` | warn | this app is not in the catalog |
| `catalog_not_allowed` | warn | this app is registered but you have not allowed it |
| `catalog_paused` | warn | a grant for this app is paused (`ergon catalog resume`) |
| `catalog_command_changed` | warn | this app registered again from another path, so its grant no longer applies |
| `client_not_installed` | skip | the client was not found on this Mac |
| `client_config_invalid` | FAIL | the client's config cannot be read, so `connect` will not edit it |
| `client_entry_missing` | warn | the client has no Ergon entry |
| `client_entry_broken` | FAIL | the entry starts a program that is not there |
| `client_entry_other_build` | warn | a per-app entry starts another build than the one checked |
| `dependency_local_path` | warn | `ergon.json` points at an Ergon checkout on this Mac and the project has the CI job, which cannot build it. Without the CI job it is printed as ok, with the command for later. Fix: `ergon upgrade --ergon-url ...` |
| `dependency_checkout_missing` | FAIL | that checkout is not there, so the app does not build |
| `access_off` | FAIL | AI access is switched off in the app's settings: no tool is listed and every call is refused |
| `access_unreadable` | FAIL | `access.json` cannot be read, which the app treats as everything off |
| `access_action_off` | warn | single actions are switched off in the app's settings |
| `catalog_client_only` | warn | the app is allowed for named clients only, so any other client gets nothing from the catalog |
| `catalog_writes_not_allowed` | warn | no grant covers the app's writes. Fix: `ergon catalog allow <app> --writes` |
| `catalog_tools_not_allowed` | warn | no grant covers some reads: added after the grant, or left out with `--only` |
| `catalog_client_narrower` | warn | a client's own grant replaces the every-client grant for it and leaves tools out |
| `catalog_no_launch` | warn | writes are allowed, but no grant lets the catalog open the closed app. Fix: `--launch` |
| `example_missing` | warn | a read has no recorded example, so `ergon verify` and CI do not check it |
| `call_limits` | ok | how many calls a client may make, at once and then per minute: the standard, or the app's own from `--call-limits` |
| `write_repeatable` | warn | a write is `--repeatable`: a client retry runs it again after a second approval |
| `write_not_pinned` | ok, a hint | a write on a live object has no `--context selection`. Right for a write that does not act on a selection, such as "create a new note"; pin one that does |
| `strong_unavailable` | FAIL | a `--strong` write needs Touch ID or a password, and this Mac has neither |
| `receiver_hook_missing` | FAIL | `--receiver hook` generated an `ErgonReceiver<Type>` protocol nothing conforms to |
| `live_object_needs_app` | warn | an action runs on an open document, window or view, and the app is closed |
| `mark_not_added` | warn | a `// @ErgonAction` mark is not in `ergon.json`, or differs from it. Fix: `ergon add --marked` |
| `mark_invalid` | warn | a mark cannot be read, so `ergon add --marked` adds nothing |

Errors a client sees during a call are a different list. See "What a client can rely on" in [mcp.md](mcp.md).

Sandbox and signing, from the built app's signature (see [shipping.md](shipping.md)). On a Debug
build the signing states are hints; on any other build they are warnings.

| State | Means | Fix |
| --- | --- | --- |
| `sandbox_container_receipts` | The app is sandboxed, so its receipts are in its container, not in `~/Library/Application Support` | Read them with `ergon log --dir <the folder it prints>` |
| `sandbox_catalog_register` | A sandboxed app cannot write the shared catalog, so opening it does not register it | `ergon catalog register <binary>` after each install |
| `old_ergon_long_socket` | Sandboxed, and the local Ergon checkout predates long socket paths: the live server does not start | Update the checkout and rebuild |
| `get_task_allow` | The signature has `get-task-allow`, which the notary service refuses | Export a Developer ID archive |
| `entitlements_dropped` | The project sets entitlements but the built signature has none | Sign again with `--entitlements`, or let Xcode sign |
| `hardened_runtime_off` | No hardened runtime in the signature | `ENABLE_HARDENED_RUNTIME = YES`; Ergon needs no exception |
| `no_timestamp` | Ad hoc signature, or no secure timestamp | Sign with a Developer ID identity and `--timestamp` |
| `nested_sandbox_client` | A client entry starts the sandboxed app under `sandbox-exec`, where it crashes | Start it unsandboxed: `ergon connect <client> --per-app` |
| `launch_target_under_tmp` | The catalog entry's app is under a temporary folder, where its bundle id does not resolve; `--launch` uses the path | Register the installed copy before shipping |

To report a problem, paste what `ergon doctor --report` prints. It has the versions, the shape of
the project and every state that is not ok. The project folder, your home folder, temporary
folders and your account name are replaced, so it is safe to post.

### `ergon doctor --fix`

Some states have a fix that is one safe command. `--fix` shows each one, asks, runs it, and
checks again:

```
Fixes, in this order:
  ergon generate --project /Users/you/Timesheet   [generated_stale]
  ergon build --project /Users/you/Timesheet   [app_not_built]
  ergon catalog register /Users/you/Timesheet/.build/debug/Timesheet   [catalog_not_registered]

Run `ergon generate --project /Users/you/Timesheet`? [Y/n]
```

| It runs | For |
| --- | --- |
| `ergon add --marked` | `mark_not_added` |
| `ergon generate` | `generated_stale`, `xcode_not_linked`, `mcp_check_failed` |
| `ergon build` | `app_not_built`, `tools_mismatch`, `mcp_check_failed` |
| `chmod 700 <folder>` | `socket_folder_unsafe` |
| `ergon catalog register <binary>` | `catalog_not_registered` |
| `ergon catalog allow <app>` (reads) | `catalog_not_allowed` |
| `ergon catalog accept <app>` (keeps every grant as it was) | `catalog_command_changed` |
| `ergon connect <client>`, only with `--clients` | `client_entry_missing`, `client_entry_broken`, `client_entry_other_build` |

`--yes` skips the questions and `--dry-run` only lists the commands. It never grants a write,
never changes the Ergon dependency and never writes code: those states keep their line of advice.
Without `--clients` it does not touch an AI client's config file, and says which command it left out.

## `ergon connect`

```console
$ ergon connect                 # where each client stands, changes nothing
$ ergon connect codex           # add the entry to Codex
$ ergon connect all --dry-run   # show the diffs for every client found, write nothing
```

Clients: `codex`, `claude-desktop`, `claude-code`, `cursor`, `gemini`, or `all` for the ones found on this Mac.

| Client | File |
|---|---|
| Codex | `~/.codex/config.toml`, or `$CODEX_HOME/config.toml` |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `~/.claude.json`, or `$CLAUDE_CONFIG_DIR/.claude.json` (user scope) |
| Cursor | `~/.cursor/mcp.json` |
| Gemini CLI | `~/.gemini/settings.json` |

By default it adds one entry named `ergon` that runs `ergon catalog mcp`. That single entry reaches every app you allowed with `ergon catalog allow`; see [local-catalog.md](local-catalog.md). `--per-app` adds this project's app on its own instead, named as `ergon.json` says, running `<App> mcp`.

What it does to the file:

1. Reads it and works out the edit. A file that is not valid JSON, or a Codex config that declares the same server as dotted keys or an inline table, is refused with a message. Nothing is written.
2. Prints the diff.
3. Asks before writing. `--yes` skips the question. Without a terminal and without `--yes` it stops after the diff.
4. Copies the file to `<name>.ergon-backup-<yyyyMMdd-HHmmss>` beside it, then replaces it in one rename, keeping its mode. If the file changed since step 1 (Claude Code rewrites `~/.claude.json` while it runs) it refuses and asks you to run it again.

The file is edited as text. Only the lines of the one entry change: other servers, key order, comments and formatting stay byte for byte. A second run finds the entry and writes nothing. An entry of the same name with another command is updated, and any other keys you added to it are kept. That holds in both formats: `env`, `cwd`, `disabled` and the rest stay as they are.

Ergon only ever rewrites or removes an entry it wrote, told by its form: the entry is named `ergon`, starts `ergon`, has the arguments `catalog mcp`, or starts a binary by its path with the one argument `mcp`. With `--per-app` the entry is named after the app, and a server of your own can carry that name (one run through `npx`, say, or a remote one). `ergon connect`, `--remove` and `ergon doctor --fix` leave it as it is and say so. Removing a Codex entry takes its subtables (`[mcp_servers.<name>.env]`) with it.

To undo, copy the backup over the file, or delete the entry.

`--live-list` (Codex only) also sets `features.mcp_tool_list_changed = true`. Codex 0.172 ships that feature off and marks it as in development. Without it an open Codex session keeps the tool list it started with, so an app you allow later appears in the next session.

Tested against Codex 0.172.0. The Claude Desktop, Claude Code and Cursor files are written in the documented shape and covered by tests, but those clients were not started to confirm it.

The sandbox and signing states were run on a real build: the `Sandboxed` fixture, built Release and
signed ad hoc with its entitlements and the hardened runtime. `ergon doctor --binary` reported
the container receipts, `sandbox_catalog_register`, `get_task_allow` and `no_timestamp`; the same
app signed again without entitlements reported `entitlements_dropped` and `hardened_runtime_off`;
a Codex entry that wraps it in `sandbox-exec` reported `nested_sandbox_client`. The container is
named under the account's home folder, not `$HOME`, because macOS keeps containers there.

### Taking the entry out again

```sh
ergon connect codex --remove            # the catalog entry
ergon connect cursor --remove --per-app # this project's own entry
```

The diff is shown and the file is backed up first, as when adding. When the file is otherwise as
`ergon connect` left it, it goes back byte for byte to what it was, and a file that connect
created is deleted. This holds after an update too. Two things cannot be known afterwards, and the
simpler start is restored: a file that held only `{}` or an empty `mcpServers` object reads the
same as no file, and a Codex file gets one final line break. An entry you changed by hand, or one
with other entries added after it, is cut on its own and the command says so. A Codex feature
flag set by `--live-list` stays.

### Check the catalog entry without a model

`ergon connect` adds one entry that starts `ergon catalog mcp`. To see that a client would get
your app's tools through it, without a Codex login or a model turn:

```sh
ergon catalog register .build/debug/Timesheet   # an Xcode app: the path ergon build prints, in ~/Library/Caches/Ergon/Build
ergon catalog allow timesheet
ergon verify --catalog
```

```
Path: Codex app-server (codex-cli 0.172.0)
Server: /Users/you/.local/bin/ergon catalog mcp
verified	timesheet__invoiceTotal {"hourlyRate":120,"project":"Acme"}	expected 600	actual 600	[codex]
1/1 verified.
```

It runs every read example of `ergon.json` under its catalog name, `<app>__<tool>`, through an
isolated Codex that starts the catalog with your catalog folder. Outside a project, name one tool:
`ergon verify --catalog --tool timesheet__invoiceTotal --arguments '{...}' --expected 600`.
When the catalog would not serve the tool, it says which of these is the case and the command
that fixes it: not registered, not allowed, registered again from another path, no such tool, or
allowed for another client only. `--direct` speaks to the catalog without Codex.

## Taking Ergon out of a project

```sh
ergon remove --all --dry-run   # every file it would change, as a diff
ergon remove --all             # lists them, asks, then does it
```

It removes every tool, the two generated files, the entry point change, the package dependency
and `ergon.json`, then the app's catalog entry and its grants (`--keep-catalog` leaves those).
`Package.swift` and the Xcode project file go back byte for byte to what they were before the
first `ergon add`. If their Ergon lines were edited by hand since, they are cut as they are and
the command says so. A generated file edited by hand stops it before anything is written, unless
you pass `--force`.

Not touched: your own code, including hooks that import Ergon (it names them, since they no longer
build), `// @ErgonAction` comments, `Package.resolved` (it pins your other packages too), the build
folder, and client config (`ergon connect <client> --remove`). When a `Package.resolved` still
pins ergon (the package's own, or the Xcode project's or workspace's under
`xcshareddata/swiftpm`), `ergon remove --all`, and `ergon remove` of the last tool, name the file
and the one step that clears it: `swift package resolve`, or in Xcode File > Packages > Resolve
Package Versions (`xcodebuild -resolvePackageDependencies`).

## Clients `ergon connect` does not write for

`ergon connect vscode`, `ergon connect zed` and `ergon connect windsurf` change nothing. Each
prints the entry to paste, the key it goes under, and where that client's documentation says it
goes, with the link. The reason is the same for all three: their documentation, read on
2026-12-19, does not give one stable file and format to write (VS Code names two; Zed's entry
lives inside a settings file that may hold comments; Windsurf's page moved and names a new file
with no example). None was confirmed in the running client.

## `ergon verify --live`: reads from the running app

`ergon verify` starts the app's binary as a second process with an empty home, so the open app
and its data are not touched, with one exception: a read marked `needsApp` (or one with a receiver)
goes to the open app when it is open, under the rules below. A tool that reads what is open in the app (the selected
document, the front window) has nothing to read there, and the check fails or passes on the
wrong data.

```sh
ergon verify --live                                   # every read with an example
ergon verify --live --tool items --expected '["tea"]' # one read
```

What a live read does to your Mac, plainly:

- It runs inside the open app on your real data. The value it returns is printed as `actual`,
  and is in `--json`.
- The app records each call in its own real receipts, as it does for any client (through Codex
  the client name is `codex-mcp-client`; a `--direct` run tags its calls with a
  `dev.ergon/correlationId` that starts with `ergon-verify-`). `--repeat` multiplies the calls
  and draws on the app's read allowance.
- A read whose function now shows a sign of changing something that nobody accepted is refused,
  not run: nothing is called. So is every live read when the project cannot be scanned, or when
  there is no `ergon.json`.
- The app is checked again right before each call. If it quit while Codex was starting, the call
  is not made.
- When the process behind the socket is not this project's build, nothing is called, and the
  message names the executable that is open. `Answered by:` names the process that answered.

The gate reads the source: it trusts the scan of the project as it is now, and the built app may
be older or newer than that source. Rebuild before a live check when the code changed. When the
system does not say which executable is behind the socket (a sandboxed app), `Answered by:` says
`unknown process` and the build is not confirmed.

The check itself keeps its empty home and its own receipt folder. The one change is that the app's
`mcp` entry is allowed to reach the open app: it gets no `ERGON_LOCAL`, and the temporary folder
the app's socket is under. The answers then come from the running app with its real data. It
calls reads only, refuses a `--tool` that is a write, and approves nothing; a write is checked
with `ergon verify --writes --live`, where you press the buttons. When the app is closed it
stops before any call with `app_not_running` and how to open the app, because a closed app's
entry may answer reads from a second process and that answer would pass for the app's. It works
through Codex (the default) and with `--direct`.

To see one read's value from the running app without guessing an expected value, use
`ergon call --live <tool> [--arguments '<json>']`. It follows the same rules: reads `ergon.json`
records only, a write is refused, and nothing is called when the app is closed, is another build,
or the read now looks like a write. A needs-app tool called without `--live` says to add it.

When the right answer is a tool error (a module that is off, nothing measured yet), name it
instead of a value: `ergon verify --live --tool cpu --expected-error 'not measured yet'`. The
case passes when the tool fails with that `dev.ergon/error` code or with a sentence that
contains those words, and fails when the tool answers with a result. It works without `--live`
too.

A read marked `"needsApp": true` in `ergon.json` needs no flag. Plain `ergon verify`, and so
`ergon init`, checks it against the app when the app is open, and when it is closed prints
`not checked <tool> app_not_running` with how to open the app. A read that was not checked does
not fail the run; a read checked with `--live` while the app is closed does.

`scripts/sandbox-check.sh <ergon> --gui` proves the same on a signed, sandboxed app, whose
socket is in its container.

## `ergon version --check`

```sh
ergon version            # this CLI's version
ergon version --check    # and the Ergon package this project's app builds with
```

The CLI writes code that calls the package, so the two have to agree on major and minor. The
package version is read from the local checkout, or from the copy SwiftPM or Xcode fetched into
the project's build folder; before the first build there is none, and it says to build once. When
they differ it prints the one command that brings them together (`ergon upgrade ...`, `swift
package update ergon`, or how to update the CLI) and exits 1. It reads files only.

## `ergon bundle`

Writes an `.mcpb` file (MCP Bundle, manifest version 0.3) that Claude Desktop installs on double-click.

```console
$ ergon bundle --app /Applications/Timesheet.app --author "Your Name"
$ ergon bundle --catalog
$ ergon bundle                  # Swift package: embeds the built executable
```

| Mode | The bundle starts |
|---|---|
| `--app <App.app>` | the installed app's own `mcp`. The launcher looks where the app was, in `/Applications` and `~/Applications`, then by bundle identifier |
| `--catalog` | `ergon catalog mcp`, looking for `ergon` where it is now, then in the usual install folders |
| `--embed <binary>` | a copy of a plain executable inside the bundle. The default for a Swift package |

The bundle does not copy a Mac app: a copied binary would run outside its `.app`, and the user would have two versions. It holds `manifest.json` and `server/launch.sh`, a few lines of shell that find the program and replace themselves with it. The manifest runs the launcher through `/bin/sh`, so the bundle still works if an installer drops the executable bit.

The manifest lists the tools from `ergon.json`. The version comes from `--version`, then the app's `Info.plist`, then `0.1.0`. The same input always gives the same bytes. `--dry-run` prints the manifest and the launcher.

Checked here: the archive unpacks with `unzip`, the manifest has every required field and no key the 0.3 schema rejects, and the unpacked launcher starts the server. Not checked: an install in Claude Desktop, and the official `mcpb validate`.
