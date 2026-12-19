# Ergon

Ergon lets a Mac app give AI clients such as Codex a small set of its own Swift functions and App Intents as MCP tools, with every write approved by the user inside the app.

![A recorded run of ergon init --example in an empty folder: it writes a small app, scans it, adds one read, builds, calls it and verifies.](docs/images/init-demo.svg)

**Early alpha.** No release is tagged yet. APIs, generated code and the `ergon.json` format can change.

| You are | Start here |
|---|---|
| A Mac app developer | [Quickstart](docs/quickstart.md): install, then `ergon init` in your project folder. [Notebook](Examples/Notebook/README.md) (SwiftUI) and [Sheaf](Examples/Sheaf/README.md) (an AppKit document app) are finished apps with every part together. |
| Building an AI client or agent | [Calling Mac apps through the catalog](docs/clients.md): the contract, error codes, a [Python client](Examples/CatalogClient/catalog_client.py) and a [Swift client](docs/clients.md#swift-client). |
| Using an app built with Ergon | [For the person using the app](docs/end-users.md): what an AI app can do, what you see, what you control. |

## In one command

No project at hand? In an empty folder, `ergon init --example --yes --ergon-path <checkout>` writes Pantry, a small Mac app, and takes it to a Codex-verified read and a catalog call. It took 46 s on our Mac after install.

From the package root of a SwiftPM or Xcode Mac app that has no Ergon code, after [installing](#install) the CLI:

```sh
ergon init
```

It scans the source, shows the functions most likely to work as a first read and lets you pick, adds them, builds the app, calls each read once and keeps what it returned as the example, verifies the tool through Codex, then registers and allows the app in the local catalog. This is a real run on the [Timesheet example](Examples/Timesheet), with `--yes` to take the first safe candidate, output shortened:

```console
$ ergon init --yes --ergon-path ~/src/ergon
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

You write no Swift for this, and the whole run took 31 s on our Mac. `ergon verify` starts an isolated `codex app-server` and calls the tool through it without a model turn, so it needs no API key and does not change your own Codex config. `init` adds reads only; add a write with `ergon add --write`. Every step it runs is a command you can also run by hand: see [what init does, by hand](docs/quickstart.md#what-init-does-by-hand).

## Who it is for

Developers of Mac apps who want an AI client to use a few chosen actions of their app, typed and checked, without writing an MCP server by hand. You pick each action, say whether it reads or writes, and give an example result. Ergon never guesses those for you.

There are two ways in:

- **A Swift function.** A function, method or computed property whose inputs and result map to JSON. `ergon scan` shows the receiver it will call, such as `Pantry.shared` or `Timesheet.load()`, and why a candidate cannot be bound.
- **An App Intent.** An existing `AppIntent` in your sources becomes a tool with the same flow. See the [Maccy example](Examples/Maccy/results.md).

## Reads and writes

- **Reads** run without asking. `ergon verify` and `ergon call` check them against your recorded example.
- **Writes** run only in the open app, after the user approves them. `<App> mcp` relays the client to the running app over a local socket that only your user id can use. The app shows a sheet with the tool name and arguments. Deny is the default button. A denied write does not run. An approved write runs once, and the same call again is refused as a duplicate. When the app is closed, `<App> mcp` still serves reads, and each write fails with a message to open the app.
- **What only the open app knows.** A tool that reads live state (a shared store, a singleton, the front document) is marked `--needs-app`. It answers from the running app, and fails with `app_not_running` while the app is closed instead of answering from an empty second process. `ergon verify --live` checks it against the open app. See [the quickstart](docs/quickstart.md#when-a-tool-reads-what-the-open-app-holds) and, for an app you already ship, [this guide](docs/guides/existing-app.md).
- **Undo** is your app's own. If the function you expose registers its change with the app's undo manager, Edit > Undo reverses it like any other edit. Ergon does not generate undo. The [CotEditor example](Examples/CotEditor/README.md) shows a live write with approval and native Undo.
- **Limits** such as `--limit hourlyRate=1...1000` are put in the tool's input schema and checked before your code runs. A typed check hook covers bounds that depend on app data.
- **Receipts** record each call in a local log as keyed digests (HMAC-SHA256), not as argument or result text. The key sits next to the log in a file only you can read. [What Ergon protects, and what it does not](docs/security.md).
- **Nothing leaves the Mac** on Ergon's account: no server, no telemetry, and no network code in what ships inside your app or in the `ergon` tool. [What Ergon stores and what leaves the Mac](docs/privacy.md).

## Requirements

- An app that runs on macOS 13 or later. The generated code and `ErgonMCP` target macOS 13; the settings pane (`ErgonAccess`) needs macOS 14.
- Xcode 26 or later to build, because the library uses the macOS 26 SDK. The manifests need Swift tools 6.1. Tested only with Xcode 27.3 and Swift 6.4.4 on macOS 27.2.
- [Codex CLI](https://github.com/openai/codex) on `PATH` for `ergon verify`. Tested with 0.172.0. Without Codex, `ergon verify --direct` speaks MCP to the app itself.
- A SwiftPM app or an Xcode project app gets every edit made for it: `Package.swift`, or the `.xcodeproj` (package, `ErgonMCP` link, generated files). `ergon build` builds an Xcode app where `call` and `verify` find it.

## Install

There is no release yet. Build the CLI from a checkout:

```sh
git clone https://github.com/EfeDurmaz16/ergon.git
cd ergon
./scripts/install.sh
```

The script builds `Tools/` with optimization (`-c debug -Xswiftc -O`) and copies `ergon` to `~/.local/bin`. Use `--prefix DIR` to install to `DIR/bin` instead. It never uses `sudo`, and it prints a `PATH` line if the folder is not on your `PATH` yet. The first build fetches swift-syntax, XcodeProj, AEXML, Spectre and PathKit and the whole install took 99 s on our Mac ([measurements](docs/reports/2026-12-19-install-time.md)). It is the slowest step of a first run; after it, `ergon init` is one command.

Keep the checkout. Until a release is tagged, `ergon init --ergon-path <checkout>` (or `ergon add --ergon-path`) points your app's `Package.swift` at it, or `--ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main` follows the branch.

A HEAD-only Homebrew formula is in [Formula/ergon.rb](Formula/ergon.rb). It builds from source and was tested from a local tap; `brew tap` by URL works only once it is on `main`. See [docs/release.md](docs/release.md).

## Get started

Follow the [quickstart](docs/quickstart.md). It runs `ergon init` on a fresh copy of the Timesheet example, shows each step `init` runs as a command of its own, then covers limits, checks, writes with approval, client setup and what to do when your source changes. For actions on the open document, a selection or a SwiftUI window's model, read [live writes](docs/live-writes.md) and [live context](docs/live-context.md).

## Use it from a client

`ergon connect codex` (or `claude-desktop`, `claude-code`, `cursor`, `gemini`) adds one entry named `ergon` that reaches every app you allowed with `ergon catalog allow`. It shows the diff, asks first and keeps a backup. `ergon doctor` names what is missing when a call fails. See [docs/connect.md](docs/connect.md).

To add one app on its own instead, `ergon add` prints both entries. Add one only when you want that client to use the app. `ergon verify` does not need them.

Codex, in `~/.codex/config.toml`:

```toml
[mcp_servers.timesheet]
command = "/path/to/Timesheet/.build/debug/Timesheet"
args = ["mcp"]
startup_timeout_sec = 30
```

Claude Desktop, in `claude_desktop_config.json` under `"mcpServers"`:

```json
"timesheet": { "command": "/path/to/Timesheet/.build/debug/Timesheet", "args": ["mcp"] }
```

Codex was tested this way. Claude Desktop was not run: the entry follows its documented format, but nobody has checked it end to end yet.

## What it is not

- Not a way to control apps you do not build. Only actions the app's developer selects are exposed.
- Not a hosted service. There is no account, server or network part: the client starts your app binary over stdio.
- Not a replacement for your own review. The developer decides what is a read. `ergon add --read` refuses a function in which the scan sees a write (a file, a default, an assignment to state, a save) until you pass `--accept-effect`, and `ergon doctor` and `ergon verify` warn when a read gains one later. The scan reads one function body and follows no calls, so a read that changes data through a helper still runs without approval.
- Not released. Nothing is published to a package index, and no Homebrew tap serves the formula yet.

## Current limits

- The approval prompt for a menu-bar-only app is a standalone panel. It is newer than the windowed sheet and has had less testing.
- `ergon add` edits `Package.swift` or the `.xcodeproj`. Only an Xcode folder without a `.xcodeproj` (a generated project not checked in) needs the manual package step; the quickstart has it.
- `ergon verify` and `ergon call` run reads only. `ergon verify --writes` checks every write without running it: listed as a write, the rules in `ergon.json`, and refused while the app is closed. `--writes --live` walks Deny, Approve and a repeat in the open app with you pressing the buttons. Nothing approves a write for you.
- After you change a selected function, run `ergon generate`. The old binding still builds and verifies until you do.
- Inputs and results must map to JSON: strings, numbers, booleans, `Date` (ISO 8601 with a time zone), `URL`, `UUID`, String enums, `Codable` structs, App Entities by id, `NSRange` and Core Graphics points, sizes and rects, optionals and arrays of those. `Data` is a base64 string, and an enum without a raw value is sent by case name. Dictionaries, nested arrays, `Decimal`, `Data` and structs with a custom `init(from:)` are not accepted as inputs.
- A running app serves up to eight clients at once. You are asked about one write at a time; others wait in line, and the sheet can deny them all.

## Other parts of this repository

These came before the CLI and are kept as experiments. You do not need them for the steps above.

- **The Swift library**: [register typed closures](docs/swift-actions.md), [bind App Intents](docs/intent-adapter.md), the [MCP handler](docs/mcp.md), a [playground](docs/playground.md) and an iOS demo that run tools with Apple's on-device model.
- **[Connect](Connect/README.md)**: an older Node.js kit with a gateway, a JavaScript starter and client examples. It runs separately from the Swift package.

## Development

```sh
swift build && swift test --skip RoutingTests      # the library
swift build --package-path Tools && swift test --package-path Tools   # the ergon CLI
```

See [CHANGELOG.md](CHANGELOG.md) for what exists in 0.1.0.

## License

[MIT](LICENSE)
