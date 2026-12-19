import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

let usage = """
usage:
  ergon init [--pick <number | name | candidate-id>[=<arguments json>]]... [--yes] [--no-catalog] [--direct]
             [--write <number | name | candidate-id> [--receiver current|hook|none] [--context selection|none] | --no-write]
             [--example] [--project path] [--target name-or-folder] [--dry-run]
             [--ergon-path path | --ergon-url url (--ergon-branch name | --ergon-from version)]
  ergon scan [path] [--target module] [--filter text] [--bindable] [--max N | --all] [--json] [--include-tests]
  ergon menus [path] [--filter text] [--json]
  ergon add [--project path] [--target name-or-folder] [--scheme name] [--configuration name] [--dry-run] [--diff]
  ergon add --marked [--project path] [--target name-or-folder] [--dry-run] [--diff]
  ergon add <candidate-id> (--read | --write) [--name tool] [--describe text] [--target name-or-folder]
            [--scheme name] [--configuration name]
            [--project path] [--ergon-path path | --ergon-url url (--ergon-branch name | --ergon-from version)]
            [--example '<arguments json>' --expect '<expected json>'] [--limit input=range]...
            [--check | --no-check] [--preview | --no-preview] [--strong | --no-strong]
            [--exactly-once | --repeatable | --window] [--accept-effect] [--about text] [--prompt text] [--call-limits reads=N/M,writes=N/M] [--receiver current|hook|menu|none]
            [--context selection|none] [--show-changes | --no-show-changes]
            [--read-context | --no-read-context] [--needs-app | --no-needs-app] [--dry-run] [--diff] [--force]
  ergon remove <tool-name> [--project path] [--dry-run] [--diff] [--force]
  ergon remove --all [--project path] [--dry-run] [--diff] [--yes] [--force] [--keep-catalog]
  ergon generate [--project path] [--about text] [--call-limits reads=N/M,writes=N/M] [--dry-run] [--diff] [--force]
  ergon list [--project path]
  ergon build [--project path] [--print]
  ergon call <tool> [--arguments '<json>'] [--live] [--project path] [--binary path]
  ergon verify [--project path] [--tool name --arguments '<json>' --expected '<json>'] [--binary path]
               [--tool name --arguments '<json>' --expected-error '<code or words>']
               [--direct] [--live] [--repeat N] [--json]
  ergon verify --catalog [--tool app__tool --arguments '<json>' --expected '<json>'] [--project path]
               [--direct] [--repeat N] [--json]
  ergon verify --writes [--live] [--project path] [--binary path] [--json]
  ergon verify --selection [--real] --with codex|claude [--repeat N] [--project path] [--binary path]
  ergon facade [--project path] [--json]
  ergon facade new <name> (--over <id> | --from <candidate-id>) (--read | --write) [--params 'a: String, b: Int']
            [--returns Type] [--paired-read name] [--command name] [--key key] [--fix param=expr]... [--file path] [--target module] [--draft-with codex|claude [--send] [--accept]]
            [--accept-effect] [--through name] [--dry-run] [--add]
  ergon describe <tool-name | candidate-id> --with codex|claude [--dry-run] [--send] [--accept] [--project path]
  ergon log [app] [--dir folder] [--project path] [--limit N] [--json]
            [--client name] [--tool name[,name]] [--result word[,word]] [--reads | --writes]
            [--since when] [--until when] [--correlation id]
  ergon log [app] [--dir folder] --export <file>
  ergon log verify <file> [--key fingerprint]
  ergon log --export-key
  ergon catalog list [--json]
  ergon catalog status [--json]
  ergon catalog doctor [--json]
  ergon catalog register <app binary> [app arguments...]
  ergon catalog register --server <app-id> <server binary> [server arguments...]
  ergon catalog allow <app-id> [--client name] [--writes [--launch]] [--only tool]...
  ergon catalog accept <app-id> [--client name]
  ergon catalog deny <app-id> [--client name]
  ergon catalog pause <app-id> [--client name]
  ergon catalog resume <app-id> [--client name]
  ergon catalog expose lazy|eager|default [--client name]
  ergon catalog mcp [--lazy | --eager]
  ergon doctor [--project path] [--binary path] [--json | --report]
  ergon doctor --fix [--clients] [--yes] [--dry-run] [--project path] [--binary path]
  ergon connect [codex | claude-desktop | claude-code | cursor | gemini | all]... [--per-app] [--project path]
                [--binary path] [--live-list] [--dry-run] [--yes] [--json]
  ergon connect <client>... --remove [--per-app [--project path] | --name entry] [--dry-run] [--yes] [--json]
  ergon bundle [--catalog | --app <App.app> | --embed <binary>] [--project path] [--output file.mcpb]
               [--version x.y.z] [--author name] [--description text] [--dry-run] [--json]
  ergon ci init [--project path] [--branch name] [--runner label] [--ergon-ref ref] [--dry-run] [--force] [--json]
  ergon version [--check [--project path] [--json]]
  ergon completions [zsh | bash | fish]
  ergon upgrade [--project path] [--ergon-url url [--ergon-from version | --ergon-branch name] | --ergon-path path]
                [--dry-run] [--force]

  init      From a project folder to a verified tool in one command: scan, show the candidates
            most likely to work as a first read, let you pick, add them, build the app, call each
            read once and record what it returned as its example, verify through Codex, then
            register the app in the catalog and allow its reads. It ends with the one command
            left: ergon connect <client>. Reads are added for you; one write is offered, never picked.
            --pick chooses without the question: a number from the list, a function name, or a
            candidate id, with the arguments for its first call after `=` when the generated
            ones would not do. --yes answers every question yes, and with no --pick takes the
            first candidate that shows no sign of changing anything. --no-catalog stops after
            verify. --direct verifies without Codex. With no --ergon-path or --ergon-url the app
            takes the Ergon package from its repository, branch main. Run it again at any time:
            what is already done is not done twice.
            After the reads verify it offers one write, the functions you marked with
            `// @ErgonAction(.write)` first, and says what the approval sheet will do. --write names
            it without the question; --yes never picks one. --receiver and --context default to
            what the scan prints for that function: --receiver current for a member of a live
            document or view, and then --context selection. The write is checked with the app
            closed (listed as a write, refused); no write is run. --no-write skips the step.
            --example first writes Pantry, a small Mac app with two reads and one marked write, into
            ./Pantry (or --project), then goes on from there. For trying ergon with no project.
            --trust-plugins, --trust-macros and --accept-arguments pass on to the build, as for
            ergon build.
  scan      Read Swift sources (files only: nothing is compiled, run, or uploaded) and list functions,
            methods, computed properties, and App Intents that could become MCP tools.
            By default it shows the 20 most likely to be useful tools, best first, each with
            the reason and the `ergon add` line. --max N shows more. --all lists every candidate
            in source order with the reason it can or cannot be bound; --filter does the same for
            the candidates whose file or name contains the text, and --bindable keeps the ones
            `ergon add` can bind. --json is never capped.
  add       Without an id: list the candidates, pick by number, and answer read or write for each.
            --marked: add every declaration with a `// @ErgonAction(.read)` or `(.write)` comment on
            the line above it. See docs/action-marker.md.
            With an id: select that candidate in ergon.json and regenerate the binding. You must
            say --read or --write.
            --scheme picks the shared scheme that builds an Xcode app target, when several run it
            and none is named after it. --configuration builds another configuration than Debug,
            such as Release; the app lands in the project's build cache under <configuration>
            (see ergon build). ergon.json keeps both.
            --limit bounds one input, advertised in its schema and checked before the app's code runs:
              number=1...10, number=1..., number=...10  value range (Int, Double)
              title=1...80                               length in characters (String)
              unit='hours|minutes'                       allowed values (String, String enum)
              tags=...10                                 most items (arrays)
              number=none                                removes the limit
            --check calls the app's own ErgonCheck<Tool> conformance first, for bounds that depend on
            app state. --preview lets a write's ErgonPreview<Tool> conformance write the approval sheet.
            --receiver binds a member of a live app object, such as a document, a window or a text view:
              current   Ergon finds the front one, or the one with focus, on every call
              hook      your ErgonReceiver<Type> conformance finds it
            --context selection pins a write to the document, text and selection shown in the approval
            prompt. If any of them changed before the write runs, nothing is written and the client
            gets context_changed.
            --read-context adds a read next to a write with --context selection, named <name>Context.
            It returns the document, an excerpt of the selection and a `context` value. A client
            passes that value to the write, which then refuses with context_changed if anything
            moved since the read, before the user is asked.
            --show-changes makes the approval prompt of a live write show the lines it would remove
            and add. The action is tried first with every change refused, so it has to edit text the
            way AppKit expects (insertText, or shouldChangeText before the change), or be a mutating
            member of a value type document, which is tried on a copy. Not for async actions.
            --strong also asks for Touch ID or the account password after the app's prompt, which a
            process pressing buttons through Accessibility cannot answer.
            A write with the same arguments within 10 minutes of a success is refused as a duplicate
            (--window, the default). --exactly-once refuses it forever; --repeatable never refuses it.
            --about records a sentence or two on what the app is. The app then serves it, with the
            list of exposed actions, as the MCP resource ergon://<app>/about. --about '' removes it.
            --call-limits sets how many calls a client may make: at once, then per minute, such as
            reads=120/1200,writes=5/30. The standard is reads=60/600,writes=5/30; --call-limits standard
            goes back to it. Every write still asks for approval.
            --read is refused when the scan found signs that the function changes something (a file
            write, an assignment to state, a save). Add it with --write, or pass --accept-effect
            after reading the code; ergon.json records which hints you accepted.
  remove    Drop a tool from ergon.json and regenerate. Removing the last one undoes the entry change.
            --all takes Ergon out of the project: every tool, the generated files, the entry
            point change, the package dependency and ergon.json, then the app's catalog entry and
            its grants (--keep-catalog leaves those). It lists every file first and asks
            (--yes skips the question). Package.swift and the Xcode project go back byte for byte
            to what they were before the first `ergon add`; if their ergon lines were edited since,
            it says so. Your own code, hooks and marker comments are not touched, and client
            config is not either: `ergon connect <client> --remove` does that.
  generate  Rebuild generated files from ergon.json and the current sources.
  menus     List the commands of the app's main menu that a storyboard, a xib or SwiftUI Commands
            declare (files only). `ergon add "menu:File > Export" --write` exposes one: the app
            asks Approve or Deny and runs it as if it was chosen from the menu, and refuses
            while the menu item is disabled. A menu built in code sends @objc actions, which
            `ergon scan` lists: add one with `--write --receiver menu`.
  list      Show the selected tools.
  build     Build the app the way ergon.json says: `swift build` for a package, xcodebuild for an
            Xcode project (unsigned, under a test bundle id when the target signs). --print shows
            the command and runs nothing. An Xcode build goes to the project's own cache folder in
            ~/Library/Caches/Ergon/Build (ERGON_BUILD_CACHE moves it), outside the source tree and
            apart from Xcode's DerivedData, reused by the next build; its place and size are printed.
            --clean removes that folder and builds nothing. Before an Xcode build it checks what
            would stop it on this Mac (a tool a script phase runs, CocoaPods, Carthage, a binary
            framework, a git submodule) and says how to fix it; --no-preflight builds anyway.
            --stub swiftlint[,swiftformat] puts a stand-in that does nothing for those tools first
            on PATH, for this build only. When the build fails, a copy of the project without
            Ergon's changes is built once to say whether the failure is the project's own;
            --no-baseline skips that. --trust-plugins and --trust-macros add
            -skipPackagePluginValidation and -skipMacroValidation to this build only, for package
            plugins and macros you trust; ergon.json cannot carry them. Arguments in ergon.json that
            pick a compiler, linker, toolchain, settings file or output folder (SWIFT_EXEC=, CC=,
            LD=, -xcconfig, -toolchain, SYMROOT= and the like) are shown and asked about once for
            each new set; with no terminal or in CI the build stops instead, unless
            --accept-arguments accepts them.
  call      Run one read through the built app's `mcp` over stdio and print its structuredContent,
            with the `ergon add ... --expect` command that records it as the example.
  verify    Call each tool through a real Codex client (an isolated `codex app-server`) and compare
            the result with the expected JSON. --direct speaks MCP to the app itself instead.
            --catalog checks the same examples through `ergon catalog mcp`, the one entry a client
            has for every app, as <app>__<tool>. It uses your catalog folder, needs no login and
            runs no model turn. The app must be registered and allowed for every client.
            A built app that does not answer `mcp --check` in 20 seconds stops the run.
            --expected-error is for a read whose right answer is a tool error: it passes when
            the tool fails with that error code or with a sentence that contains those words.
            --live answers the reads from the running app, for a tool that reads what is open
            there: the check still has its own empty home, but the app's `mcp` entry relays to
            the open app. It calls reads only, approves nothing, and says to open the app when
            it is closed.
            --writes checks every write without running it: listed as a write, the approval and
            repeat rules ergon.json records, and refused while the app is closed. --writes --live
            walks each write with an example through Deny, Approve and a repeat in the open app;
            you press the buttons, and it changes real data once per write.
            --selection asks a model, through your own `codex` or `claude` command line login,
            which tool it would call for each tool's own request (`ergon add ... --prompt "..."`),
            among all the app's tools. It reports per tool and names the tool a miss went to, so
            you see which descriptions a model confuses. The model is sent tool names,
            descriptions, inputs and your requests. No tool is called. It never runs in CI.
            --real is the slower, truer form: Codex is connected to the app's own MCP server
            and the tools it calls for each request are recorded. The server runs with empty
            home, catalog and receipts folders and never reaches the open app. Reads run in it;
            writes are listed, cannot run there and are never approved. Each run stops when
            the wanted tool or any write is called.
  facade    For what a user would ask an app that scan cannot bind: live objects, callbacks,
            private members. With no argument it lists the objects the app keeps (shared
            instances, file-scope objects, the app delegate) and what it already answers from
            outside (URL handlers, command lists, AppleScript commands, App Intents).
            `facade new` writes one static function into <App>Answers.swift, beside the object
            it calls, with the access to that object written and the rest marked <#...#>.
            --over names a listed id. --from starts from a member scan refused and keeps its
            signature: an app-owned receiver becomes the app's own object, and a completion
            handler is wrapped so the call returns its value. Over a command list it writes
            the whole function and limits the argument to the list's names. The file is public
            when generated code lands in another module. --draft-with asks your own codex or
            claude login to fill the marked spots: the text is shown before it is sent and the
            draft before it is kept. It prints the `ergon add` line; --add runs it when no
            marked spot is left. --paired-read <name> goes with --write: it also writes the read
            that shows what the write did and names it in the write's description. Over a URL
            handler or a distributed notification the facade calls or posts what the app already
            answers, without bringing the app forward. Over a command list, --read writes only
            the list of names and --command <name> a tool for that one command. Over a store
            the app reads by key, --key <key> copies the app's own read of that key. With --from,
            an app record parameter becomes an id looked up on what the app keeps, and a record
            result becomes a small Codable struct of its plain fields. --fix param=expression
            gives a parameter no client can send (a protocol, a key enum) one value. A key built
            from names, such as module@name in an interpolated string, is listed as {module}@{name} and its names
            become arguments.
  describe  Ask a model to draft one tool's description, through your own `codex` or `claude`
            command line login. Ergon holds no key. The model is sent the declaration, doc
            comment, body and up to five callers from your source files, and nothing else: it
            runs in an empty folder with its tools off. The exact text is printed first and
            nothing is sent until you answer yes or pass --send; --dry-run prints it and sends
            nothing. String literals that read as credentials are replaced before sending.
            The draft is printed next to the
            description built from the declaration alone. It is stored in ergon.json only when
            you answer yes, or pass --accept; your source is never changed. For a candidate that
            is not a tool yet, it prints the `ergon add` line with the draft. It never runs on
            its own and never in CI.
  log       Show what AI clients did through an app: time, tool, read or write, result and
            duration, and the client's own name for itself when it gave one. Arguments and results are never printed. The app is the one named, else
            the one in this project's ergon.json, else the only app with a log. --dir reads a
            folder directly, for a sandboxed app or a custom receipts folder. Exits 1 when a
            log's hash chain does not verify.
            The first line sums up the calls shown. Filters choose them, and all that are given must match:
              --client codex                 the client's own name, any case; - for calls with no name
              --tool logWork,invoiceTotal    one tool or several
              --result denied,failed         ran, approved, denied, expired, not-run, failed, interrupted, undone
              --reads, --writes              one kind
              --since 2h, --until 2026-12-18 a time ago (30m, 2h, 7d) or a local date, with a time if you like
            The chain is always checked over the whole log, whatever the filters.
            --export <file> writes every receipt of the app to one signed file for someone else to
            check, and prints the key's fingerprint. ergon log verify <file> checks such a file from
            the file alone: the signature, each log's digest and every chain. Pass --key with the
            fingerprint the exporter gave you, or the check cannot tell who signed. --export-key
            prints this Mac's fingerprint. The file holds the receipts as the app stored them.

  catalog   The apps on this Mac that a client may reach through one MCP entry.
            list      registered apps, their tools and grants. --json: see docs/local-catalog.md.
            register  runs `<binary> mcp [app arguments] --register`; the app writes its own entry.
                      Apps built with Ergon also register themselves when they launch.
                      --server lists any stdio MCP server's tools and writes its entry as <app-id>.
            allow     lets `catalog mcp` serve the app's registered reads (and writes with --writes),
                      or only the named tools. New apps are not allowed until you run this.
                      --client limits the grant to one client by the name it sends (codex, claude):
                      a visibility preference, not a security boundary.
                      --launch: a write while the app is closed opens it and waits for it first.
            accept    after an app registers again from another place, moves its grants to the new
                      command and keeps each one as it was (client, tools, pause, launch).
                      --client accepts only that client's grant (`*` for the every-client one).
            deny      removes the app's grants, or one client's. Its next call fails.
            mcp       one stdio MCP server for every allowed app. Tools are named <app-id>__<tool>,
                      plus ergon_apps. Each call goes to that app's own `mcp`, which checks its
                      inputs and asks in the app before a write. Configure your client once.
            The catalog lives in ~/Library/Application Support/Ergon/Catalog, or $ERGON_CATALOG_DIR.

  doctor    Check the toolchain, ergon.json, generated files, the built app (`mcp --check`), the live
            app, the catalog and each client's config. Every problem has a name and a one-line fix.
            Changes nothing. Exits 1 when a check fails.
            --report prints the result as text to paste into an issue: versions, the shape of
            the project and every state that is not ok, with the project folder, your home
            folder, temporary folders and your account name replaced.
            --fix runs the fixes that are one safe command: regenerate, add marked functions,
            build, register and allow reads in the catalog, tighten a folder. Each command is
            shown first and you are asked before it runs (--yes skips the question, --dry-run
            only lists them). It never grants a write and never changes the Ergon dependency. A
            fix that edits an AI client's config file runs only with --clients as well. It checks
            again afterwards and prints what is left.
  version   Print this CLI's version. --check compares it with the Ergon package the project's
            app builds with (its local checkout, or the copy fetched into the build folder) and
            prints the command that brings them together when major or minor differ. Exits 1
            when they differ or the package is not fetched yet. Reads files only.
  completions  Print the completion script for a shell, made from this usage text. For zsh, save
            it as _ergon in a folder on $fpath; for bash, source it; for fish, save it as
            ~/.config/fish/completions/ergon.fish.
  connect   Add the MCP entry to a client's config. By default the one catalog entry
            (`ergon catalog mcp`) that reaches every allowed app; --per-app adds this project's
            app on its own instead. The file is backed up beside itself first, the diff is shown,
            and you are asked before anything is written (--yes skips the question). Other entries
            are left byte for byte; a second run changes nothing. With no client, shows each one.
            --live-list also sets Codex's features.mcp_tool_list_changed, so an open Codex session
            sees an app you allow later. Codex ships it off and marks it as in development.
            --remove takes the entry out again (the catalog entry, or with --per-app this
            project's). When the file is otherwise as connect left it, it goes back byte for byte
            to what it was, and a file connect created is deleted. A Codex feature flag stays.
  bundle    Write an .mcpb file that Claude Desktop installs on double-click. It holds a manifest
            and a launcher that starts the installed app's `mcp` (--app), the ergon catalog
            (--catalog), or a copy of a plain executable (--embed, the default for a Swift package).
  ci init   Write .github/workflows/ergon.yml at the repository root. On every pull request it
            installs ergon, checks the generated files match ergon.json, builds the app and runs
            `ergon verify --direct`. --ergon-ref pins the ergon version CI builds (default: main).
            A workflow that ergon did not write is left alone unless you pass --force.
  upgrade   Bring a project to this ergon: ergon.json to the format it reads, and every generated
            file rebuilt. With --ergon-url (and --ergon-from or --ergon-branch) or --ergon-path it
            also moves the app from one source of the Ergon package to another, in ergon.json and
            in the one .package line of Package.swift or the package reference of the Xcode
            project. A local checkout cannot be resolved in CI or on another Mac; the URL can.

add, remove and generate print one line per file they write. --dry-run prints every change as a
diff and writes nothing; --diff prints the diff and writes.
Generated files carry an `ergon:generated` hash line; a hand-edited one is refused unless --force.
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    fflush(stdout)  // Notes printed before the failure stay above it when both streams are piped.
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

struct Options {
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]
    /// Options that may repeat, in order.
    var lists: [String: [String]] = [:]
}

/// Options that may be given more than once.
let repeatable: Set<String> = ["--limit", "--only", "--pick", "--fix"]

func parse(_ arguments: [String], flags: Set<String>, values: Set<String>) -> Options {
    var options = Options()
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if flags.contains(argument) {
            options.flags.insert(argument)
        } else if values.contains(argument) {
            guard index + 1 < arguments.count else { fail("\(argument) needs a value\n\n" + usageForThisCommand(), code: 64) }
            if repeatable.contains(argument) { options.lists[argument, default: []].append(arguments[index + 1]) }
            else { options.values[argument] = arguments[index + 1] }
            index += 1
        } else if argument.hasPrefix("--") {
            fail("unknown option \(argument)\n\n" + usageForThisCommand(), code: 64)
        } else {
            options.positional.append(argument)
        }
        index += 1
    }
    return options
}

func builtHookWarnings(_ binary: String, timeout: TimeInterval = 20) -> (lines: [String], missingCheck: Bool) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["mcp", "--check"]
    var environment = ProcessInfo.processInfo.environment
    environment["ERGON_LOCAL"] = "1"
    process.environment = environment
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = pipe
    do { try process.run() } catch { return ([], false) }
    // `mcp --check` prints and exits before any window. A binary that keeps running instead is
    // not an Ergon server, or reaches the entry too late; waiting longer would not change that.
    let timedOut = TimedOut()
    let timer = DispatchWorkItem {
        guard process.isRunning else { return }
        timedOut.set()
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timer.cancel()
    if timedOut.value {
        fail("`\(binary) mcp --check` did not finish in \(Int(timeout)) seconds, so nothing was verified. "
            + "An Ergon app answers it at once and exits. Check that this is the built app, that it calls the generated entry "
            + "before it opens a window (ergon generate, then rebuild), and run the command yourself to see what it does.")
    }
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("warning: ") }
    return (lines, process.terminationStatus == 65)
}

private final class TimedOut: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

func parseJSON(_ text: String, _ flag: String) throws -> JSON {
    do { return try JSON.parse(text) } catch { throw AddError("\(flag) is not valid JSON: \(text)") }
}

func shell(_ executable: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The built app executable: --binary, or the SwiftPM product named in ergon.json.
func appBinary(_ options: Options, _ workspace: Workspace, _ manifest: ErgonManifest?) -> String {
    let binary: String
    if let explicit = options.values["--binary"] {
        // A client starts the entry from its own folder, so a relative path would point nowhere.
        binary = URL(filePath: explicit, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
    } else if let manifest, manifest.target.kind == .swiftpm, let name = manifest.target.name {
        guard let bin = shell("/usr/bin/env", ["swift", "build", "--show-bin-path", "--package-path", workspace.root]) else {
            fail("`swift build --show-bin-path` failed in \(workspace.root).")
        }
        binary = bin + "/" + name
    } else if let manifest, let built = workspace.xcodeBinary(manifest) {
        binary = built
    } else {
        fail("Pass --binary <path to the built app executable>.", code: 64)
    }
    guard FileManager.default.isExecutableFile(atPath: binary) else {
        fail("No built app at \(binary). Build it first: ergon build (runs \(manifest.flatMap(workspace.xcodeBuildCommand) ?? "swift build")).")
    }
    return binary
}
