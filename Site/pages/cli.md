# CLI reference

`ergon` selects the actions your app exposes, generates the binding, and checks it. This page follows the usage text built into `ergon` (`Tools/Sources/ergon/Commands/Support.swift`). The build copies each synopsis from that text, so the lines below are the ones `ergon` accepts.

Two rules hold for every command that writes:

- Every change is printed as a diff before it is written. `--dry-run` stops after the diff.
- Generated files carry an `ergon:generated` hash line; a hand-edited one is refused unless `--force`.

## Start a project

### `ergon init`

```usage
ergon init [--pick <number | name | candidate-id>[=<arguments json>]]... [--yes] [--no-catalog] [--direct]
           [--write <number | name | candidate-id> [--receiver current|hook|none] [--context selection|none] | --no-write]
           [--example] [--project path] [--target name-or-folder] [--dry-run]
           [--ergon-path path | --ergon-url url (--ergon-branch name | --ergon-from version)]
```

From a project folder to a verified tool in one command: scan, pick, add, build, call each read once and keep the result as its example, verify through Codex, then register and allow the app in the catalog. It ends with the one command left, `ergon connect <client>`. Reads are added for you; one write is offered after they verify, never picked by `--yes`. See [the quickstart](../../docs/quickstart.md#3-run-ergon-init) and [what init does, by hand](../../docs/quickstart.md#what-init-does-by-hand).

- **`--write`:** name the write to add after the reads verify, instead of answering the question. Functions marked `// @ErgonAction(.write)` are listed first. `--receiver` and `--context` default to what `ergon scan` prints for it. The write is checked with the app closed; none is run. `--no-write` skips the step.
- **`--example`:** first write Pantry, a small Mac app with two reads and one marked write, into `./Pantry` (or `--project`), then go on from there.
- **`--pick`:** choose without the question: a number from the list, a function name or a candidate id, with the arguments for its first call after `=`.
- **`--yes`:** answer every question yes; with no `--pick`, take the first candidate that shows no sign of changing anything.
- **`--no-catalog`** stops after verify. **`--direct`** verifies without Codex.

## Find and select actions

### `ergon scan`

```usage
ergon scan [path] [--json] [--include-tests]
```

Read Swift sources (files only: nothing is compiled, run, or uploaded) and list functions, methods, computed properties, and App Intents that could become MCP tools.

### `ergon menus`

```usage
ergon menus [path] [--filter text] [--json]
```

List the commands of the app's main menu that a storyboard, a xib or SwiftUI `Commands` declare (files only). `ergon add "menu:File > Export" --write` exposes one as a tool: the app asks Approve or Deny, runs it as if it was chosen from the menu, and refuses while the menu item is disabled. See [menu commands](../../docs/live-context.md#menu-commands).

### `ergon add`

```usage
ergon add [--project path] [--target name-or-folder] [--dry-run]
ergon add --marked [--project path] [--target name-or-folder] [--dry-run]
ergon add <candidate-id> (--read | --write) [--name tool] [--description text] [--target name-or-folder]
          [--project path] [--ergon-path path | --ergon-url url (--ergon-branch name | --ergon-from version)]
          [--example '<arguments json>' --expect '<expected json>'] [--limit input=range]...
          [--check | --no-check] [--preview | --no-preview] [--strong | --no-strong]
          [--exactly-once | --repeatable | --window] [--receiver current|hook|none]
          [--context selection|none] [--dry-run] [--force]
```

- **Without an id:** list the candidates, pick by number, and answer read or write for each.
- **`--marked`:** add every declaration with a `// @ErgonAction(.read)` or `(.write)` comment on the line above it. See [Marking actions in code](../../docs/action-marker.md).
- **With an id:** select that candidate in `ergon.json` and regenerate the binding. You must say `--read` or `--write`.

| Option | What it does |
| --- | --- |
| `--limit` | Bounds one input, advertised in its schema and checked before the app's code runs. The forms are below. |
| `--check` | Calls the app's own `ErgonCheck<Tool>` conformance first, for bounds that depend on app state. |
| `--preview` | Lets a write's `ErgonPreview<Tool>` conformance write the approval sheet. |
| `--receiver current` | Binds a member of a live app object, such as a document, a window or a text view. Ergon finds the front one, or the one with focus, on every call. |
| `--receiver hook` | As `current`, but your `ErgonReceiver<Type>` conformance finds the object. |
| `--context selection` | Pins a write to the document, text and selection shown in the approval prompt. If any of them changed before the write runs, nothing is written and the client gets `context_changed`. |
| `--strong` | Also asks for Touch ID or the account password after the app's prompt, which a process pressing buttons through Accessibility cannot answer. |
| `--window` | The default. A write with the same arguments within 10 minutes of a success is refused as a duplicate. |
| `--exactly-once` | Refuses that repeat forever. |
| `--repeatable` | Never refuses it. |

The forms of `--limit`:

| Form | Bounds |
| --- | --- |
| `number=1...10`, `number=1...`, `number=...10` | value range (Int, Double) |
| `title=1...80` | length in characters (String) |
| `unit='hours\|minutes'` | allowed values (String, String enum) |
| `tags=...10` | most items (arrays) |
| `number=none` | removes the limit |

The [quickstart](../../docs/quickstart.md) walks through `--example`, `--expect`, `--limit` and `--check` on a real app, and [live writes](../../docs/live-writes.md) covers `--receiver` and `--context`.

### `ergon remove`

```usage
ergon remove <tool-name> [--project path] [--dry-run] [--force]
ergon remove --all [--yes] [--keep-catalog] [--project path] [--dry-run] [--force]
```

Drop a tool from `ergon.json` and regenerate. Removing the last one undoes the entry change. `--all` takes Ergon out of the project: the generated files, `ergon.json`, the package or project reference and the entry change, and the app's catalog entry. It lists what it will change and asks first. See [taking Ergon out of a project](../../docs/connect.md#taking-ergon-out-of-a-project).

### `ergon generate`

```usage
ergon generate [--project path] [--dry-run] [--force]
```

Rebuild generated files from `ergon.json` and the current sources.

### `ergon describe`

```usage
ergon describe <tool-name | candidate-id> --with codex|claude [--accept] [--dry-run] [--project path]
```

Ask a model to draft one tool's description, through your own `codex` or `claude` command line login. Ergon holds no key. The model sees the declaration, its doc comment and body, and up to five callers, and runs in an empty folder with its tools off. The draft is printed next to the description built from the declaration; it is stored in `ergon.json` only when you answer yes or pass `--accept`. Your source is never changed, and it never runs on its own or in CI.

### `ergon facade`

```usage
ergon facade [--project path] [--json]
ergon facade new <name> (--over <id> | --from <candidate-id>) (--read | --write) [--params 'a: String, b: Int']
            [--returns Type] [--file path] [--target module] [--draft-with codex|claude [--send] [--accept]]
            [--dry-run] [--add]
```

`ergon facade` lists what the app keeps and answers to. `ergon facade new <name>` writes one Swift function over one of them, so `ergon add` can expose it.

### `ergon list`

```usage
ergon list [--project path]
```

Show the selected tools.

## Build and check

### `ergon build`

```usage
ergon build [--project path] [--print]
```

Builds the app where `ergon call` and `ergon verify` find it: `swift build` for a package, and for an Xcode app the `xcodebuild` line that `ergon add` prints. `--print` shows the line without running it. See [An Xcode app](../../docs/quickstart.md#an-xcode-app).

### `ergon call`

```usage
ergon call <tool> [--arguments '<json>'] [--live] [--project path] [--binary path]
```

Run one read through the built app's `mcp` over stdio and print its `structuredContent`, with the `ergon add ... --expect` command that records it as the example. With `--live` the read is answered by the open app on its real data, under the rules of `ergon verify --live`.

### `ergon verify`

```usage
ergon verify [--project path] [--tool name --arguments '<json>' --expected '<json>'] [--binary path]
             [--tool name --arguments '<json>' --expected-error '<code or words>']
             [--direct] [--live] [--repeat N] [--json]
ergon verify --writes [--live] [--project path] [--binary path] [--json]
```

Call each tool through a real Codex client (an isolated `codex app-server`) and compare the result with the expected JSON. `--direct` speaks MCP to the app itself instead.

`--writes` checks every write without running it: listed as a write, the approval and repeat rules `ergon.json` records, and refused while the app is closed. `--writes --live` walks each write with an example through Deny, Approve and a repeat in the open app; you press the buttons, and it changes real data once per write.

### `ergon log`

```usage
ergon log [app] [--dir folder] [--project path] [--limit N] [--json]
```

Show what AI clients did through an app: time, tool, read or write, result and duration, and the client's own name for itself when it gave one. Arguments and results are never printed. The app is the one named, else the one in this project's `ergon.json`, else the only app with a log. `--dir` reads a folder directly, for a sandboxed app or a custom receipts folder. Exits 1 when a log's hash chain does not verify.

The first line sums up the calls shown: how many, by how many clients, how many changes were made and denied, and when the last call was. Filters choose the calls, and all that are given must match. The chain is always checked over the whole log.

| Option | What it shows |
| --- | --- |
| `--client codex` | Calls by the client with that name, any case. `-` shows calls that gave no name. |
| `--tool logWork,invoiceTotal` | One tool or several. |
| `--result denied,failed` | `ran`, `approved`, `denied`, `not-run`, `failed`, `interrupted` or `undone`. |
| `--reads`, `--writes` | One kind. |
| `--since 2h`, `--until 2026-12-18` | A time ago (`30m`, `2h`, `7d`) or a local date, with a time if you like. `--since` includes its moment, `--until` does not. |

## The catalog

```usage
ergon catalog list [--json]
ergon catalog register <app binary> [app arguments...]
ergon catalog register --server <app-id> <server binary> [server arguments...]
ergon catalog allow <app-id> [--client name] [--writes [--launch]] [--only tool]...
ergon catalog deny <app-id> [--client name]
ergon catalog mcp
```

The apps on this Mac that a client may reach through one MCP entry. The catalog lives in `~/Library/Application Support/Ergon/Catalog`, or `$ERGON_CATALOG_DIR`.

| Subcommand | What it does |
| --- | --- |
| `list` | Registered apps, their tools and grants. For `--json`, see [the local catalog](../../docs/local-catalog.md#ergon-catalog-list---json). |
| `register` | Runs `<binary> mcp [app arguments] --register`; the app writes its own entry. Apps built with Ergon also register themselves when they launch. `--server` lists any stdio MCP server's tools and writes its entry as `<app-id>`. |
| `allow` | Lets `catalog mcp` serve the app's registered reads (and writes with `--writes`), or only the named tools. New apps are not allowed until you run this. `--client` limits the grant to one client by the name it sends (codex, claude): a visibility preference, not a security boundary. `--launch`: a write while the app is closed opens it and waits for it first. |
| `deny` | Removes the app's grants, or one client's. Its next call fails. |
| `mcp` | One stdio MCP server for every allowed app. Tools are named `<app-id>__<tool>`, plus `ergon_apps`. Each call goes to that app's own `mcp`, which checks its inputs and asks in the app before a write. Configure your client once. |

## Connect a client

### `ergon doctor`

```usage
ergon doctor [--project path] [--binary path] [--json | --report] [--fix [--clients] [--yes] [--dry-run]]
```

Check the toolchain, `ergon.json`, generated files, the built app (`mcp --check`), the live app, the catalog and each client's config. Every problem has a name and a one-line fix. Changes nothing. Exits 1 when a check fails. The names are listed in [Connect a client](../../docs/connect.md#ergon-doctor).

### `ergon version`

```usage
ergon version [--check [--project path] [--json]]
```

Print this CLI's version. `--check` compares it with the Ergon package the project's app builds with and prints the one command that brings them together when they differ.

### `ergon completions`

```usage
ergon completions [zsh | bash | fish]
```

Print the completion script for a shell. It is made from the usage text, so it lists exactly the commands and flags this `ergon` takes.

```sh
ergon completions zsh > ~/.zsh/completions/_ergon      # a folder on $fpath
ergon completions bash > ~/.ergon-completion.bash      # then source it from ~/.bashrc
ergon completions fish > ~/.config/fish/completions/ergon.fish
```

### `ergon connect`

```usage
ergon connect [codex | claude-desktop | claude-code | cursor | gemini | all]... [--per-app] [--project path]
              [--binary path] [--live-list] [--remove] [--dry-run] [--yes] [--json]
```

Add the MCP entry to a client's config. By default the one catalog entry (`ergon catalog mcp`) that reaches every allowed app; `--per-app` adds this project's app on its own instead. The file is backed up beside itself first, the diff is shown, and you are asked before anything is written (`--yes` skips the question). Other entries are left byte for byte; a second run changes nothing. With no client, shows each one.

`--remove` takes the entry back out. When nothing else was in the file, the file is as it was before, or gone if `connect` created it; a backup is kept either way.

`--live-list` also sets Codex's `features.mcp_tool_list_changed`, so an open Codex session sees an app you allow later. Codex ships it off and marks it as in development.

### `ergon bundle`

```usage
ergon bundle [--catalog | --app <App.app> | --embed <binary>] [--project path] [--output file.mcpb]
             [--version x.y.z] [--author name] [--description text] [--dry-run] [--json]
```

Write an `.mcpb` file that Claude Desktop installs on double-click. It holds a manifest and a launcher that starts the installed app's `mcp` (`--app`), the ergon catalog (`--catalog`), or a copy of a plain executable (`--embed`, the default for a Swift package).

## Keep it working

### `ergon ci init`

```usage
ergon ci init [--project path] [--branch name] [--runner label] [--ergon-ref ref] [--dry-run] [--force] [--json]
```

Write `.github/workflows/ergon.yml` at the repository root. On every pull request it installs ergon, checks the generated files match `ergon.json`, builds the app and runs `ergon verify --direct`. `--ergon-ref` pins the ergon version CI builds (default: `main`). A workflow that ergon did not write is left alone unless you pass `--force`. See [Verify in CI](../../docs/ci.md).

### `ergon upgrade`

```usage
ergon upgrade [--project path] [--ergon-url url [--ergon-from version | --ergon-branch name] | --ergon-path path]
              [--dry-run] [--force]
```

Bring a project to this ergon: `ergon.json` to the format it reads, and every generated file rebuilt. With `--ergon-url` (and `--ergon-from` or `--ergon-branch`) or `--ergon-path` it also moves the app from one source of the Ergon package to another, in `ergon.json` and in the one `.package` line of `Package.swift`. A local checkout cannot be resolved in CI or on another Mac; the URL can. SwiftPM projects only for now.
