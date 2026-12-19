# Quickstart: expose a Swift function to Codex

This guide takes a Mac app with no Ergon code and makes one of its functions callable by Codex over MCP. It uses a copy of the [Timesheet example](../Examples/Timesheet), a small SwiftUI app, so every command and value below works as written. For your own app, run the same commands from its package root.

You need:

- Xcode 26 or later. Tested with Xcode 27.3 and Swift 6.4.4.
- [Codex CLI](https://github.com/openai/codex) on `PATH`, tested with 0.172.0. It does not need an API key for `ergon verify`: Ergon starts an isolated `codex app-server` and calls the tool directly, without a model turn. Your `~/.codex/config.toml` is not read or changed.

Machine time is about 2 minutes: on our Mac the CLI install took 99 s from nothing ([measurements](reports/2026-12-19-install-time.md)), then `ergon init` took 31 s for the app build, the first call, Codex verification and the catalog. Reading along takes 10 minutes the first time.

This walk-through starts from zero on the small Timesheet example. To see a finished app with reads, writes, live context, the access pane and the catalog together, open [Notebook](../Examples/Notebook/README.md), a SwiftUI app with a model class, or [Sheaf](../Examples/Sheaf/README.md), an AppKit document app whose menu commands are the actions.

## 1. Install the `ergon` command

```sh
git clone https://github.com/EfeDurmaz16/ergon.git
cd ergon
./scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"   # with --prefix DIR: export PATH="DIR/bin:$PATH"
ergon --version
```

The script builds `Tools/` with optimization (`-c debug -Xswiftc -O`) and installs `ergon` to `~/.local/bin`. Pass `--prefix DIR` to install to `DIR/bin`. It never uses `sudo`.

Keep this checkout. Your app's `Package.swift` will point at it until a release is tagged.

## 2. Copy the example app

From the checkout:

```sh
ERGON="$PWD"
cp -R Examples/Timesheet ~/Timesheet
cd ~/Timesheet
```

`$ERGON` is used in step 3 and in the commands by hand. If you open a new terminal, set it again to the absolute path of your checkout.

## 3. Run `ergon init`

To try it with no app at all, run `ergon init --example --yes --ergon-path "$ERGON"` in an empty folder instead: it writes Pantry, a small Mac app with two reads and one marked write, and goes on from there.

```sh
ergon init --ergon-path "$ERGON"
```

`init` scans the source, lists the candidates most likely to work as a first read and asks which to add. Then it adds them, builds the app, calls each read once, shows what it returned and keeps that as its example, verifies through Codex, and registers and allows the app in the local catalog. Pass `--yes` to take the first candidate that shows no sign of changing anything, or `--pick <number | name>` to choose without the question. On Timesheet with `--yes`, output shortened:

```text
== Scan /Users/you/Timesheet
6 candidates, 5 can become tools, 0 already are.
Picked for you (--yes): Sources/Timesheet/Timesheet.swift#Timesheet.projects()

== Add

# 'Sources/Timesheet/Timesheet.swift#Timesheet.projects()'
  new      Sources/Timesheet/ErgonActions.generated.swift  +44 -0
  new      Sources/Timesheet/ErgonEntry.generated.swift  +16 -0
  changed  Sources/Timesheet/App.swift  +0 -1  @main moves from TimesheetApp to the generated ErgonEntry, which starts the MCP server for `Timesheet mcp` and otherwise calls TimesheetApp.main().
  changed  Package.swift  +4 -1  Adds the ergon package and the ErgonMCP product to Timesheet.
  new      ergon.json  +31 -0
Wrote 5 file(s): Sources/Timesheet/ErgonActions.generated.swift, Sources/Timesheet/ErgonEntry.generated.swift, Sources/Timesheet/App.swift, Package.swift, ergon.json
For every changed line, run it with --diff, or look with git diff.

== Build
swift build --package-path '/Users/you/Timesheet'
Building. The full log is in /Users/you/Timesheet/.build/ergon-build.log
Built in 22 s.

== First call
projects {} returned ["Acme","Northwind"]
  changed  ergon.json  +10 -1
Wrote 1 file(s): ergon.json
For every changed line, run it with --diff, or look with git diff.

== Verify
Starting Codex and the app's server...
Path: Codex app-server (codex-cli 0.172.0)
Server: /Users/you/Timesheet/.build/out/Products/Debug/Timesheet mcp
Startup: 5.9 s, tool list 23 ms
verified	projects {}	expected ["Acme","Northwind"]	actual ["Acme","Northwind"]	[codex]
1/1 verified.

== A write (optional)
The scan found no function that looks like a write. Add one later: ergon add <id> --write

== Catalog
Registered timesheet in /Users/you/Library/Application Support/Ergon/Catalog/
projects	read
Not allowed yet. Review the tools above, then run `ergon catalog allow timesheet`.
Allowed timesheet for any client: /Users/you/Timesheet/.build/out/Products/Debug/Timesheet mcp
	timesheet__projects	read
Path: direct MCP over stdio, not a Codex verification
Server: /Users/you/.local/bin/ergon catalog mcp
Startup: 0.3 s, tool list 29 ms
verified	timesheet__projects {}	expected ["Acme","Northwind"]	actual ["Acme","Northwind"]	[direct]
1/1 verified.

Done. Timesheet answers as timesheet__projects.
One command left, for the client you use:
  ergon connect codex          (or claude-desktop, claude-code, cursor, gemini)
```

That is your first verified call. Run the printed `ergon connect` line for your client, see [Connect a client](#connect-a-client). Check the recorded example in `ergon.json`: `init` keeps what the function returned, so a wrong function gives a wrong example. `init` adds reads only; add a write with `ergon add --write`, see [Writes](#writes). Run `init` again at any time; it keeps what is already added. `--no-catalog` stops after verify, and `--direct` verifies without Codex.

## What init does, by hand

Each step of `init` is a command of its own. Run them one by one to choose the arguments and expected value yourself, or when `init` stops and you want to see where.

### Find candidates

```sh
ergon scan . --all
```

`scan` reads source files only. Nothing is compiled, run or uploaded. Without `--all` it prints a short list: the candidates most likely to work as a first read, each with the `ergon add` line to paste. With `--all` it lists functions, methods, computed properties and App Intents with their JSON types and the receiver Ergon will call them on. Candidates it cannot bind say why and how to fix it:

```text
  15:17    staticMethod     Timesheet.load(from:)
           not bound  [notCodable] return type: `Timesheet` is not Encodable
                      fix: add `Codable` conformance to `Timesheet`; its stored properties already map to JSON
  41:10    method           Timesheet.invoiceTotal(for:hourlyRate:)
           func invoiceTotal(for project: String, hourlyRate: Int) -> Int
           bindable   (project: string, hourlyRate: integer) -> integer   receiver: Timesheet.load()
           add        ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)' --read
```

A large project shows the first 50 candidates and a line with how many are hidden; narrow it with `--filter <text>` or `--bindable`, or pass `--all`. Each bindable row ends with an `ergon add` line to paste, with the id quoted for the shell and every flag the candidate needs. It says `--write` when a hint suggests the member changes something; the choice is yours. `ergon scan . --json` prints every candidate as JSON.

### Select a read and give it an example

```sh
ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)' --read \
  --ergon-path "$ERGON" \
  --example '{"project":"Acme","hourlyRate":120}' --expect '600' --dry-run
```

`--dry-run` prints every change as a diff and writes nothing. Run the same command again without `--dry-run` to write. Then `add` prints one line per file it writes; pass `--diff` to see the diff as well.

`add` writes five files:

| File | Change |
| --- | --- |
| `ergon.json` | The selected tools, their effect, limits and examples. This is the file you review. |
| `Sources/Timesheet/ErgonActions.generated.swift` | The binding. Do not edit it; `ergon generate` rewrites it. |
| `Sources/Timesheet/ErgonEntry.generated.swift` | A new `@main` that starts the MCP server for `Timesheet mcp` and otherwise launches the app as before. |
| `Sources/Timesheet/App.swift` | Removes `@main` from `TimesheetApp`. For an app with `main.swift`, `add` inserts two marked lines there instead. |
| `Package.swift` | Adds the dependency and the `ErgonMCP` product, as below. |

```swift
    dependencies: [
        .package(name: "ergon", path: "/absolute/path/to/your/ergon/checkout"),
    ],
    targets: [
        .executableTarget(name: "Timesheet", dependencies: [.product(name: "ErgonMCP", package: "ergon")])
    ]
```

`--expect` is the exact JSON the tool must return, compared by type and value: `600` and `"600"` are different. If you do not know the value yet, leave out `--example` and `--expect` and see [Find the expected value](#find-the-expected-value).

Pass `--ergon-path` only for the first `add`. Later `add` calls reuse it from `ergon.json`.

### Build and check

```sh
swift build
.build/debug/Timesheet mcp --check
```

```text
invoiceTotal	read
```

`mcp --check` lists each exposed tool and its effect. Running the app without `mcp` starts it as before.

### Verify through Codex

```sh
ergon verify
```

```text
Starting Codex and the app's server...
Path: Codex app-server (codex-cli 0.172.0)
Server: /Users/you/Timesheet/.build/out/Products/Debug/Timesheet mcp
Startup: 5.9 s, tool list 25 ms
verified	invoiceTotal {"hourlyRate":120,"project":"Acme"}	expected 600	actual 600	[codex]
1/1 verified.
```

A mismatch or a wrong type exits nonzero and shows both values. Add `--repeat 10 --json` for startup, first-call and warm timings. `--direct` speaks MCP to the app without Codex, which is useful when Codex is not installed.

## Find the expected value

`ergon verify` needs an example for every read. To see what a read returns, select it without an example, build, and call it once:

```sh
ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)' --read
swift build
ergon call hoursLogged --arguments '{"project":"Acme"}'
```

```text
5

Check the value is right, then record it (only ergon.json changes):
  ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)' --read --example '{"project":"Acme"}' --expect '5'
```

Check that the value is correct before you run the printed line. Only `ergon.json` changes, so no rebuild is needed. Run `ergon verify` again and both tools are checked. `call` refuses writes.

## When a tool reads what the open app holds

The reads above load their data from a file, so any process gets the same answer. Most real apps are different: what a user would ask about lives in the running app, in a shared store, a singleton, the app delegate. `<App> mcp` is a second process. Asked while it serves reads by itself, such a tool answers from a fresh, empty copy and looks like it works.

Say the app keeps this in memory:

```swift
@MainActor final class Session {
    static let shared = Session()
    var notes: [String] = []
}

enum SessionAnswers {
    /// The notes typed since Timesheet was opened, oldest first. Empty right after launch.
    @MainActor static func sessionNotes() -> [String] { Session.shared.notes }
}
```

Mark the tool as one that needs the running app:

```sh
ergon add 'Sources/Timesheet/Session.swift#SessionAnswers.sessionNotes()' --read --needs-app
ergon build
```

```text
sessionNotes is served by the running Timesheet app only. While Timesheet is closed the call fails with app_not_running and nothing runs.
```

Now the tool has two states, and both are honest:

| Timesheet is | A client that calls `sessionNotes` gets |
| --- | --- |
| open | the answer from the open app, with its real data |
| closed | the error `app_not_running`, and none of your code runs |

`ergon call` and plain `ergon verify` run the tool in a process of their own, so for this tool they report that the app is not running. Check it against the open app instead. Open Timesheet, give it state you can recognise, then:

```sh
ergon verify --live --tool sessionNotes --expected '["standup at 10"]'
```

```text
Path: Codex app-server (codex-cli 0.172.0)
Server: /Users/you/Timesheet/.build/out/Products/Debug/Timesheet mcp
Live: the answers come from the running Timesheet, with its real data. Only reads are called; no write is run or approved.
Startup: 2.1 s, tool list 51 ms
verified	sessionNotes {}	expected ["standup at 10"]	actual ["standup at 10"]	[codex]
1/1 verified.
```

A pass means the answer came from the open app, because only the open app has that note. With the app closed, `verify --live` stops before any call and says how to open it. `--live` calls reads only and approves nothing. When the right answer is an error, such as a module that is off, pass `--expected-error '<code or words>'` in place of `--expected`.

A tool added with `--receiver current`, `hook` or `menu` needs the running app without the flag. [Tools that need the running app](live-context.md#tools-that-need-the-running-app) has the full table.

When what a user would ask lives in the running app (a shared store, the app delegate, a callback API), scan cannot bind it directly. `ergon facade` lists the objects the app keeps and the commands it already answers from outside, and writes the small function in between:

```sh
ergon facade
ergon facade new placeFrontWindow --over commands:Placement --write
ergon facade new savedLayouts --from 'Sources/Tiler/Layout.swift#Layout.savedLayouts(matching:completion:)' --read
```

The function goes into `<App>Answers.swift` beside the object it calls. Access to that object is written; anything Ergon cannot know is marked `<#like this#>` for you to finish. The command prints the `ergon add` line, with a limit on any argument that has a closed set of values.

For an app you already ship, with its state behind long-lived objects, a notification or a callback, read [Give an AI client access to an app you already ship](guides/existing-app.md). It has the facade for four common app shapes.

## Descriptions a model can choose by

A model picks a tool by its description. `ergon add` uses the doc comment, or builds a sentence from the declaration when there is none. That sentence says what the tool takes and returns. It cannot say when to call it.

Two commands help, and both are opt-in. They ask a model through your own `codex` or `claude` command line login, so Ergon holds no key and the calls count against your own plan. Neither runs on its own, and both refuse to run in CI.

```sh
ergon describe hoursLogged --with codex
```

The model is sent the declaration, doc comment, body and up to five callers of that one function, copied from your source files. It runs in an empty folder with its tools off, so it cannot read the rest of the project. The exact text is printed first, and nothing is sent until you answer yes (or pass `--send`); `--dry-run` prints it and sends nothing. String literals that read as credentials are replaced with `<redacted>` before sending. The draft is printed next to the description built from the declaration alone. Read it against the code. It is stored in `ergon.json` only when you answer yes or pass `--accept`. Your source is not changed. A draft takes about half a minute to a minute and a half.

```sh
ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)' --read \
  --prompt "How many hours have I put into Acme so far?"
ergon verify --selection --with codex
```

`--prompt` stores something a person might type that this tool should be chosen for. `verify --selection` shows the model every tool's name, description and inputs, then each request, and asks which tool it would call. No tool is called, so writes are safe to check.

```
picked  hoursLogged  "How many hours have I put into Acme so far?"
missed  projects     "What am I working on?"   0/1, the model chose hoursLogged
```

A miss names the tool the model chose instead: those two descriptions are the ones to tell apart. `--repeat 3` asks three times per tool, since a model's answer can vary. The command exits 1 when any tool is missed.

That check is fast and only asks for a name. `--real` is slower and truer: Codex is connected to your app's own MCP server and the tools it actually calls are recorded.

```sh
ergon verify --selection --real --with codex
```

```
picked  addNote      "Jot down a note called Groceries that says milk and eggs."
picked  hoursLogged  "How many hours have I put into Acme so far?"   after calling projects
```

The server runs with empty home, catalog and receipts folders and never reaches your open app. Reads run in it. Writes are listed, cannot run there and are never approved. Each run stops when the wanted tool or any write is called, so a model that looks something up first is shown as such and not counted as a miss. Codex runs without your config and without its shell tool; only its login is used. `--real` works with `--with codex` only.

## Limits

Some functions trap or misbehave on inputs their types allow, such as an index past the end of a list or a rate of zero. Put the bounds next to the binding:

```sh
ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)' --read \
  --limit hourlyRate=1...1000 --limit project=1...40
```

The input's type says what a range means:

| Input | `--limit` | Means |
| --- | --- | --- |
| `Int`, `Double` | `number=1...10`, `number=1...`, `number=...10` | the value |
| `String` | `title=1...80` | the length in characters |
| `String`, String enum | `unit='hours\|minutes'` | the allowed values |
| array | `tags=...10` | the most items |

`number=none` removes a limit. Limits are stored in `ergon.json`, shown to the client in the tool's `inputSchema`, and checked before your code runs. The server checks with the same schema the client sees, so the two cannot disagree. A call outside a limit gets a tool error that names it, such as `hourlyRate must be at least 1.`

### How many calls a client may make

Every app has call limits: by default a client may make 60 reads at once and then 600 a minute, and 5 writes at once and then 30 a minute. A client over the limit gets the error `rate_limited` with the seconds to wait. To set your own:

```sh
ergon generate --call-limits reads=120/1200,writes=5/30
```

The numbers go into `ergon.json` as `callLimits`, and `ergon doctor` prints the ones in force. `--call-limits standard` goes back to the default.

### Checks that depend on app data

A bound such as "the project must exist" needs code. Add `--check`:

```sh
ergon add 'Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)' --read --check
```

The generated file now declares a protocol with the tool's typed arguments:

```swift
protocol ErgonCheckInvoiceTotal {
    @MainActor static func checkInvoiceTotal(project: String, hourlyRate: Int) async throws
}
```

Conform to it in a file of your own, for example `Sources/Timesheet/ErgonChecks.swift`:

```swift
import ErgonMCP

extension ErgonActions: ErgonCheckInvoiceTotal {
    static func checkInvoiceTotal(project: String, hourlyRate: Int) async throws {
        let projects = Timesheet.load().projects()
        if !projects.contains(where: { $0.caseInsensitiveCompare(project) == .orderedSame }) {
            throw InputRejected("project must be one of: \(projects.joined(separator: ", ")).")
        }
    }
}
```

Rebuild with `swift build`. The check runs before the action. For a write it runs before the approval sheet and again after approval. The `InputRejected` text becomes the tool error and nothing else of the tool runs. Any other error is reported without its text. Without the conformance, no check runs. An optional input arrives as an optional parameter, such as `number: Int?`.

`ergon call` with a rejected input exits 1 and prints the same message the client sees: `The tool returned an error: project must be one of: Acme, Northwind.`

## Writes

A write is a function that changes something. To try one, add this file to your copy as `Sources/Timesheet/Log.swift`:

```swift
import Foundation

enum TimeLog {
    /// Log minutes on a project for today. Returns the project's new total in minutes.
    static func logWork(project: String, minutes: Int) throws -> Int {
        var sheet = Timesheet.load()
        sheet.entries.append(Entry(project: project, day: "2026-12-18", minutes: minutes, note: ""))
        let url = Timesheet.defaultURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(sheet.entries).write(to: url)
        return sheet.entries.filter { $0.project == project }.reduce(0) { $0 + $1.minutes }
    }
}
```

`ergon scan .` now ends its `add` line for this function with `--write`, and `ergon scan . --all` shows why: `hints fileSystemWrite(...)`. Hints are evidence only; you decide the effect. Select it as a write:

```sh
ergon add 'Sources/Timesheet/Log.swift#TimeLog.logWork(project:minutes:)' --write --limit minutes=1...600
swift build
.build/debug/Timesheet mcp --check
```

```text
hoursLogged	read
invoiceTotal	read
logWork	write
```

This is how a write runs:

- `Timesheet mcp` relays the client to the running app over a local socket, `ergon-<uid>/Timesheet-<key>.sock` in the app's temporary folder, where the key stands for this copy of the app. Only processes with your user id can connect.
- The app shows a sheet on its front window with the tool name and arguments. Deny is the default button and Escape denies.
- A denied write does not run and leaves a `denied` receipt. An approved write runs once. The same call with the same arguments within 10 minutes is refused as a duplicate, so a client's retry never runs twice; after that it can run again, after a new approval. For a write that must never repeat, such as a payment, call `.exactlyOnce()` on the tool. For a write whose repeat is the point, such as adding one more line, call `.repeatable()`. A prompt nobody answers for five minutes is denied.
- A sheet nobody answers closes after 5 minutes. Nothing runs, the client gets `approval_timeout`, the app shows one small notice that a request expired, and the history says Expired, not Denied.
- When the app is closed, `Timesheet mcp` serves your reads itself. Writes stay listed, and each call fails without running with `Timesheet is not running. Open Timesheet to approve this write.`
- Several AI clients can stay connected to the running app at once, such as Codex and Claude Desktop. Reads from all of them are answered. You are asked about one write at a time; a write from any client while the sheet is open waits in line, the sheet says how many are waiting and has a Deny All button, and it says which client asked, by the name that client gave.
- Every failed call carries a stable code in `_meta["dev.ergon/error"].code`, such as `denied`, `duplicate` or `app_not_running`. [docs/mcp.md](mcp.md#what-a-client-can-rely-on) lists them.

To see the sheet, start the app with `.build/debug/Timesheet`, then ask your client to call `logWork`. The sample write stores data in `~/Library/Application Support/Timesheet/entries.json`. Delete that file to go back to the sample entries.

For a friendlier sheet, add `--preview` and conform to the generated `ErgonPreview<Tool>` protocol in your own file. Keep it pure: it runs before the user decides.

`ergon verify` and `ergon call` check reads only, and without `--live` they do not reach your running app: they set `ERGON_LOCAL=1`, which makes `<App> mcp` serve reads from its own process. (`--live`, and a read marked `needsApp` while the app is open, read from the running app; [connect.md](connect.md) says what that touches.) Nothing approves a write for you.

Writes have their own check, and it runs none of them:

```bash
ergon verify --writes
```

It starts `<App> mcp` the same isolated way and checks, for every write in `ergon.json`, that the app lists it as a write, that the approval and repeat rules it states match the file (`--strong`, `--exactly-once`, `--repeatable`), and that a call is refused with the code `app_not_running` while the app is closed. A write that answers with a result fails the run, because it ran with nobody approving. It also fails when the app serves a write that `ergon.json` does not list. This is safe in CI.

In your app's own tests you can answer a write without the sheet. The generated `ErgonActions` has two members that exist only in a debug build:

```swift
ErgonActions.confirmWriteForTesting = { approval in approval.toolName == "addNote" }  // approve this one, deny the rest
ErgonActions.startLiveForTesting()  // serve now, without waiting for the app to finish launching
``` The seam is compiled where the `DEBUG` condition is set, which Xcode's templates and `swift build` do for a debug build. An Xcode project whose Debug configuration does not set `SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG` has no seam in any build.

A release build has neither, and no environment variable, launch argument or file can set them in any build, so this is not a way around the prompt in the app you ship. Set `confirmWriteForTesting` back to `nil` to get the sheet again.

To see the whole flow once, open the app and run `ergon verify --writes --live`. For each write that has a recorded example it calls the write three times: you press Deny and it expects the code `denied`, you press Approve and it compares the result with the example, and the same call again must come back as `duplicate` without a new prompt (skipped for a repeatable write). You press the buttons; nothing in Ergon approves a write for you, and there is no test switch that does. It changes the app's real data once per write, so it asks you to type `yes` first.

`scripts/live-write-check.sh` in the Ergon checkout does all of this on a throwaway copy of Timesheet: the closed check, the live walk, and two clients connected at once with one strong write. It takes about two minutes and needs you at the prompt.

Undo is your app's own. Ergon does not generate it. If your write registers its change with the window's undo manager, Edit > Undo reverses it. The [CotEditor live example](../Examples/CotEditor/Live) does this.

The sheet attaches to the app's visible window. A menu-bar-only app with no window gets the same prompt as a standalone panel.

### Actions on the open document

Most actions in a document app are methods of a live object: a document, a window controller, a text view. A new instance would not be the one the user sees, so `ergon scan` lists these with the receiver `current <Type>` and puts `--receiver current` on the `add` line it prints:

```sh
ergon add 'Sources/Editor/EditorTextView.swift#EditorTextView.sortLines(_:)' --write \
    --receiver current --context selection
```

- `--receiver current` finds the object again on every call: the front document, the front window or its controller, the view with focus in the front window, or the model a SwiftUI view attached with `.ergonLive(model)`. With nothing open the call fails with `No document is open in <App>. Open one first.` and the user is not asked.
- `--receiver hook` generates an `ErgonReceiver<Type>` protocol instead. Conform `ErgonActions` to it and return the object yourself, or nil when there is none. Use it for UIKit and for objects the front window does not lead to.
- An `@IBAction` parameter such as `sender: Any?` is not an input. The generated call passes nil.
- `--check` and `--preview` hooks of such an action get the object as their first parameter, `receiver:`.

`--context selection` pins a write to what the user approved. When the write is staged, Ergon records the document, the window, a hash of the text and the selected ranges. After Approve it reads them again, and once more on the main actor inside the handler, right before your method runs. If anything differs, nothing is written and the client gets the code `context_changed` with the reason: the selection moved, the text was edited, another document or window is in front, or it was closed. The client should read the state again and ask again. The same call on another selection is a new write, not a duplicate.

Without `--preview`, the sheet of a pinned write shows the document name and the selected text or rows.

A table, a SwiftUI `List` or `TextEditor`, and a model class that a SwiftUI window shows work the same way. [Live writes](live-writes.md) says what each one needs and what the user sees.

### Approve writes in a hand-written entry

Without `ergon add`, wire the same thing yourself:

```swift
// In the app, once it has launched. Keep the returned value.
live = try MCPServer.serveOverSocket(
    name: "MyApp", actions: actions, reads: ["selectionInfo"], writes: ["deleteLines"],
    confirmWrite: { await WriteAlert.confirm($0, attachedTo: documentWindow) })

// In the entry point, before AppKit starts.
MCPServer.serveIfRequested(
    name: "MyApp", actions: actions, reads: ["selectionInfo"], writes: ["deleteLines"],
    liveSocket: "MyApp", whenAppIsClosed: .readsOnly)
```

The app listens on `ergon-<uid>/MyApp-<key>.sock` in its temporary folder (`NSTemporaryDirectory()`) and serves only peers with the same user id. `<key>` is eight hex digits that stand for the executable's path, so two copies of the app do not answer for each other. `mcp` copies bytes both ways and decides nothing. If the client disconnects while the sheet is open, the write is denied and receipted. `.readsOnly` serves reads from the `mcp` process when the app is closed; `.refuse` lists every tool and fails each call with a message to open the app. stderr says which. Up to eight clients are served at once, each with its own handshake; one more gets error `-32001` with the id of its first request and a message that names the app, and is then closed. [Examples/CotEditor/Live](../Examples/CotEditor/Live) wires this into CotEditor.

## Connect a client

The short way is `ergon connect codex` (or `claude-desktop`, `claude-code`, `cursor`, `gemini`, `all`). It adds one `ergon` entry that runs `ergon catalog mcp`, shows the diff, asks before writing and keeps a backup of the client's file. Then allow the app with `ergon catalog allow <app>`, below. `ergon doctor` names what is missing when a call fails. Details are in [connect.md](connect.md). If you build your own client, read [clients.md](clients.md): the contract, a [Python client](../Examples/CatalogClient/catalog_client.py) and a [Swift client](clients.md#swift-client).

To add one app on its own instead, `ergon add` prints the entries for Codex (`~/.codex/config.toml`) and Claude Desktop (`claude_desktop_config.json`, under `"mcpServers"`). They point at `.build/debug/<App> mcp`. `ergon verify` does not need them. Add one only when you want that client to use the app, and rebuild the app after each change to `ergon.json`.

Codex was tested with these entries. Claude Desktop was not run; its entry follows the documented format but is unchecked.

### One entry for every app

Instead of one client entry per app, configure the client once with the local catalog. `ergon connect codex` writes this into `~/.codex/config.toml` with the absolute path of the `ergon` you ran, so you do not have to look it up:

```toml
[mcp_servers.ergon]
command = "/Users/you/.local/bin/ergon"
args = ["catalog", "mcp"]
startup_timeout_sec = 30
```

The other clients' files are listed in [connect.md](connect.md). Then add apps without touching the client again. From `~/Timesheet`:

```sh
ergon catalog register .build/debug/Timesheet   # or launch the app once: it registers itself
ergon catalog list                               # registered apps, their tools, and what is allowed
ergon catalog allow timesheet                    # reads only; add --writes, or --only <tool>
ergon doctor                                     # checks the build, the catalog and each client, no model call
ergon verify --catalog                           # calls each example as timesheet__<tool> through `ergon catalog mcp`
```

`ergon verify --catalog` speaks to the same `ergon catalog mcp` entry a client starts, so it is the check that a client using that entry will reach the app. It uses your catalog folder, needs no login and runs no model turn. The app must be registered and allowed.

For an Xcode app the binary is `~/Library/Caches/Ergon/Build/<project>-<hash>/Debug/<App>.app/Contents/MacOS/<App>`; `ergon add` and `ergon build` print the exact path. `ergon catalog deny timesheet` takes the grant back. When the app moves or is rebuilt somewhere else, its grant stops working until you run `ergon catalog accept timesheet`, which keeps every grant as it was for the new path. The catalog lives in `~/Library/Application Support/Ergon/Catalog`; set `$ERGON_CATALOG_DIR` to keep a test catalog elsewhere.

A newly registered app is not allowed. `ergon catalog mcp` lists each allowed tool as `<app>__<tool>`, such as `timesheet__invoiceTotal`, starts the app's own `mcp` on first use and passes each call through unchanged. Limits, checks and the in-app approval for writes still run in the app. Moving or replacing the app binary, or adding a tool, needs another `allow`. An open Codex 0.172 session picks up a newly allowed app in a new session. The optional `features.mcp_tool_list_changed = true` makes an open session re-list too; Codex marks it under development. `--client codex` or `--client claude-code` limits a grant to one client, and `--writes --launch` opens a closed app for a write. Per-client grants, `ergon_apps`, error codes, the naming rules and `list --json` are in [the local catalog](local-catalog.md).

## When the source changes

`ergon generate` rebuilds the bindings from `ergon.json`. If a selected function was renamed or its signature changed, `generate` names it and stops. Run `ergon remove <tool>` and `ergon add` it again with its new id. The previously generated binding can still build and pass `verify` until you regenerate, so run `ergon generate` after editing a selected function.

`ergon list` shows the selected tools. `ergon remove <tool>` drops one; removing the last one restores your original entry point.

To pick tools in the source instead of by id, put `// @ErgonAction(.read)` or `// @ErgonAction(.write)` on the line above each declaration and run `ergon add --marked`. See [action-marker.md](action-marker.md).

To move off the local checkout, run `ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main`. It rewrites `ergon.json`, the package reference in `Package.swift` or the `.xcodeproj`, and every generated file, and prints the diff first. A local `--ergon-path` cannot be resolved in CI or on another Mac; the URL can.

## An Xcode app

`ergon add` edits the `.xcodeproj` for you. It adds the ergon package, links the `ErgonMCP` library to the app target and puts the generated files in its Sources phase. Only `project.pbxproj` changes; schemes and user data are left alone. These are the commands as run on an unmodified clone of [Maccy](https://github.com/p0deje/Maccy) (commit `4f63376`):

```sh
git clone https://github.com/p0deje/Maccy.git /tmp/Maccy
cd /tmp/Maccy && git checkout 4f63376
ergon scan .
ergon add 'Maccy/Extensions/String+Shortened.swift#String.shortened(to:)' --read --ergon-path "$ERGON"
ergon build
ergon call shortened --arguments '{"self":"Ergon in an Xcode project","maxLength":9}'
ergon add 'Maccy/Extensions/String+Shortened.swift#String.shortened(to:)' --read \
  --example '{"maxLength":9,"self":"Ergon in an Xcode project"}' --expect '"Ergon in "'
ergon verify
```

The first `ergon build` also fetches Maccy's own packages, such as Sparkle; it took 61 s on our Mac. The diff is 23 added lines in `Maccy.xcodeproj/project.pbxproj` and one removed `@main` line in `MaccyApp.swift`. `ergon call` prints `"Ergon in "`, and `ergon verify` prints `1/1 verified.` through Codex. No window opens: `Maccy mcp` serves the tool and exits with the client.

`ergon build` runs the line `ergon add` prints. For Maccy that is:

```sh
xcodebuild -project Maccy.xcodeproj -scheme Maccy -configuration Debug \
  -derivedDataPath $CACHE/DerivedData -clonedSourcePackagesDirPath $CACHE/SourcePackages \
  'PRODUCT_BUNDLE_IDENTIFIER=$(ERGON_BUNDLE_ID_$(TARGET_NAME:c99extidentifier):default=$(inherited))' \
  'ERGON_BUNDLE_ID_Maccy=org.p0deje.Maccy.ergon-test' CODE_SIGNING_ALLOWED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO SYMROOT=$CACHE build
```

`$CACHE` stands for the project's build cache, `~/Library/Caches/Ergon/Build/<folder name>-<hash of its path>`.

(`ergon add` prints it with absolute paths; `ergon build --print` shows it without running it.) What decides the line:

- **Scheme or target.** A shared scheme that runs the app target (`xcshareddata/xcschemes`) is used with `-scheme`: the one named after the target, or the only one. When several run it and none has its name, `ergon add` asks which, and `ergon add <id>` fails with `Pass --scheme <name>` and the list. Without a shared scheme the line uses `-target`.
- **Configuration.** Debug, unless `--configuration Release` (or any configuration the project has, such as a custom Beta) picks another. ergon.json keeps the scheme and the configuration, and a later `ergon add --configuration <name>` changes it.
- **Workspace.** When an `.xcworkspace` next to the project lists it, as CocoaPods writes one, the line uses `-workspace` with the shared scheme. Only the app project is edited, never `Pods.xcodeproj`. If the workspace has no shared scheme for the app, ergon says so: tick Shared for it in Product > Scheme > Manage Schemes.
- **Signing.** When the target signs with a team (`DEVELOPMENT_TEAM`), with a certificate identity such as "Developer ID Application" (`CODE_SIGN_IDENTITY`), with a provisioning profile, has entitlements only a team's profile allows (iCloud, push, keychain sharing, any `com.apple.developer` key), embeds frameworks (an Embed Frameworks phase, or a package that ships a binary framework, as Sparkle does), or runs in the App Sandbox, the line builds it unsigned (`CODE_SIGNING_ALLOWED=NO`) with `.ergon-test` added to the app target's bundle id. A team needs its certificate; a vendor-signed framework does not load in an ad hoc signed app; a signed sandboxed app keeps its receipt log in its container, where `ergon call` and `ergon log` do not look (see [shipping.md](shipping.md)). The test bundle id keeps the build apart from the app you have installed. Each target reads `ERGON_BUNDLE_ID_<its name>` and keeps its own id when that is not set, so Pods and package resource bundles keep theirs. Extensions and login items whose id starts with the app's move under the test id too (`<app id>.ergon-test.Share`), because Xcode refuses to embed a bundle whose id does not start with the app's. `ergon add` and `ergon build` print which of these applies, and list every entitlement the unsigned build leaves out and why. The project's signing settings are never changed on disk: the difference is only on the xcodebuild command line, and the keychain is not used.
- **Build cache.** Everything the build writes (the app, derived data, intermediates, logs, resolved packages) goes to the project's own folder in `~/Library/Caches/Ergon/Build`. It is outside the source tree, so the project's SwiftLint, SwiftGen or file scans never see it, and apart from Xcode's `~/Library/Developer/Xcode/DerivedData`, so it never collides with your own Xcode builds. The next `ergon build` reuses it. `ergon build` prints its place and size after each build; `ergon build --clean` removes it, and `ERGON_BUILD_CACHE=<folder>` moves the whole cache. A `-target` line (no shared scheme) cannot take `-derivedDataPath`, so it gets `-IDECustomDerivedDataLocation=$CACHE/DerivedData` and `OBJROOT=$CACHE/Intermediates` instead. Earlier versions built into `.build/xcode` inside the project; `ergon build` says so when that folder is still there, with the command that removes it. Every generated Swift file starts with `// swiftlint:disable all` under its stamp line.
- **Before and after the build.** `ergon build` first checks what would stop the build on this Mac, and stops with the fix when it finds one: a tool a script phase runs that is not installed (SwiftLint, SwiftFormat, SwiftGen, Sourcery and others; a phase that checks with `which` first is fine), a Podfile whose Pods are not installed or do not match Podfile.lock (`pod install`), a Cartfile whose frameworks are not built (`carthage bootstrap`), a binary framework the project links that is not in the folder, and a git submodule that is not checked out. xcodebuild cannot skip a script phase, and ergon never edits one, so for tools that only check code there is `ergon build --stub swiftlint`: a stand-in that does nothing is first on PATH for that build only. Tools that write code the build needs (SwiftGen) must be installed. `--no-preflight` builds anyway. When the build fails, ergon reads the log for the cause (a failed script phase and the tool it missed, an untrusted plugin or macro, a module that was never fetched), then builds a copy of the project without Ergon's changes once and says plainly whether the failure is the project's own or comes from what ergon added. The copy is an APFS clone in a temporary folder, removed afterwards; your folder is only read. `--no-baseline` skips it.
- **Several platforms.** With no `--target`, ergon picks the app target that builds for macOS: an iOS app or an iPad app beside it is left out, and named when there is still a choice to make. A multiplatform target (Supported Destinations with Mac, so `SUPPORTED_PLATFORMS` has `macosx`) is fine; its build line names macOS (`-destination generic/platform=macOS`, or `-sdk macosx` without a shared scheme), so xcodebuild does not build the iOS side. A Mac Catalyst target (`SUPPORTS_MACCATALYST`) is refused with the reason: ErgonMCP does not build for Mac Catalyst, since its context reader uses AppKit. Add Mac as a destination of the target, or add a macOS app target.
- **Generated projects.** When an XcodeGen spec (`project.yml`) or a Tuist manifest (`Project.swift`) next to the `.xcodeproj` describes the app target, the next `xcodegen generate` or `tuist generate` writes the project again without Ergon's package. If git does not keep the `.xcodeproj` (it is ignored or was never added, so every checkout regenerates it), `ergon add` stops before writing anything and prints the exact lines to add to the spec: the Ergon package and the ErgonMCP dependency of the target. Regenerate, then run `ergon add` again; it goes ahead once the spec names ErgonMCP. If git keeps the `.xcodeproj` as well, `ergon add` edits it and notes the same spec lines, for the day you regenerate. Outside git, ergon cannot tell a generated project from one kept by hand, and says nothing.
- **Extra arguments.** `"xcodebuildArguments"` in ergon.json's `"target"` adds arguments to every Ergon build line: `ergon build`, and the line doctor and CI print, for example a `SETTING=value` override. ergon runs xcodebuild with an argument list, never through a shell, so nothing in the field is read as shell syntax. Command-line xcodebuild stops at "Validate plug-in" or "Validate macro" until a package plugin (CodeEdit runs SwiftLint's) or a package's macro is trusted in Xcode. ergon notes which ones it found and never skips the check by itself, since trusting the code is your call: trust it in Xcode once, or pass `ergon build --trust-plugins` / `--trust-macros` (also on `ergon init`), which add `-skipPackagePluginValidation` / `-skipMacroValidation` to that build only and say so on every build. ergon.json cannot carry those two flags: a committed file would turn off the check for everyone who builds the project, so `ergon build` refuses it with the fix. Arguments that pick a compiler, linker, toolchain, settings file or output folder (`SWIFT_EXEC=`, `CC=`, `LD=`, `OTHER_SWIFT_FLAGS=`, `-xcconfig`, `-toolchain`, `SYMROOT=` and the like) are shown before the first build that uses them and asked about once for each new set; the approval is kept for you in the project's build cache, not in the project. With no terminal, or in CI, the build stops with the list instead of waiting, unless `--accept-arguments` (on `ergon build` or `ergon init`) accepts them. `ergon add` keeps the field.
- **Packages.** Swift packages resolve into `$CACHE/SourcePackages`. A binary framework is only visible once its package is resolved, so `ergon build` resolves first (`-resolvePackageDependencies`) when the app links remote packages, then prints the line again with what it found. For Maccy that adds Sparkle to the note.

The app lands in `$CACHE/<configuration>/<App>.app`, where `ergon call`, `ergon verify` and `ergon doctor` look for it.

Where the project is:

- One `.xcodeproj` in the folder: that one.
- None in the folder, and exactly one a folder down (such as `sources/App.xcodeproj`): that one. `ergon.json` stays in the folder you ran from. [LocalizationEditor](https://github.com/igorkulman/iOSLocalizationEditor) works this way from its repository root.
- Several, as in a workspace of several projects: pass `--project path/to/App.xcodeproj`. `ergon.json` then sits next to that project, so each app project of a workspace gets its own. A candidate id copied from `ergon scan` in the workspace folder works as printed. The build line uses `-project`, so a project that builds only inside the workspace (it needs another project's framework) is not covered yet. Later commands run from the repository root find it there when it is the only `ergon.json` one folder down, so `--project` is needed only on `add`.
- Several app targets: pass `--target <name>`, or answer the question `ergon add` asks. A candidate in a file only another app target compiles is refused. A login item or helper app that the app target depends on does not count, so an app with a login item needs no `--target`.
- An action in a framework target of the same project, which the app embeds: the generated file imports the framework, and the declaration must be `public`. Such a framework is signed with the app, so it does not send the build unsigned.
- A target with no Frameworks phase (XcodeGen leaves it out when nothing is linked) gets one, and `remove` takes it out again.

Project shapes checked by the tests, each with `add`, a build with ErgonMCP, `mcp --check` and `remove` back to the same bytes: one SwiftUI app, several app targets, an AppKit `@NSApplicationMain` app with a local package, a project one folder down, a CocoaPods-style workspace, XcodeGen output (SwiftUI, mixed Objective-C and Swift with a bridging header, a menu bar `LSUIElement` app, a sandboxed hardened app, an app with a share extension and a login item, an app whose action is in its framework, a workspace of two app projects, two app targets with Beta and Release schemes and configurations) and a project shaped like Tuist output (tuist itself was not run). `ergon upgrade` between a checkout, a branch, another branch and a version, then `remove`, also restores every one of them byte for byte.

`ergon remove` takes the package, the link and the generated files out again; removing the last tool restores the project file byte for byte. It also finds the ergon package reference after the project or the checkout moved.

ergon refuses a target that deploys below macOS 13 (or a package whose `platforms` say so), builds for another platform, or uses Swift below 5, before it writes anything. An Xcode folder without a `.xcodeproj` gets the manual step: in Xcode, File > Add Package Dependencies, then add `ErgonMCP` to the app target, and pass `--binary <path to App.app>/Contents/MacOS/<App>` to `ergon call` and `ergon verify`.

## After a release is tagged

This is a draft. No release exists yet, so these commands do not work today.

```sh
brew tap efedurmaz16/ergon https://github.com/EfeDurmaz16/ergon.git   # once Formula/ergon.rb is on main
brew install efedurmaz16/ergon/ergon                                    # needs a tagged release; until then add --HEAD
ergon add '<id>' --read --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-from 0.1.0
```

With `--ergon-url`, `add` writes `.package(url: "https://github.com/EfeDurmaz16/ergon.git", from: "0.1.0")` into `Package.swift` instead of a path, so the app no longer needs a local checkout.

Until a tag exists, follow a branch instead. This works today, for SwiftPM and Xcode apps alike:

```sh
ergon add '<id>' --read --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main
```

`Package.swift` gets `.package(url: ..., branch: "main")`; an Xcode project gets a package reference with a branch requirement. When ergon.json later names another source (a local checkout, another URL, a version), the next `ergon generate` or `ergon upgrade` replaces the package reference in place and keeps `ErgonMCP` linked to the app target.
