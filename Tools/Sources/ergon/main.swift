import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

let usage = """
usage:
  ergon scan [path] [--json] [--include-tests]
  ergon add <candidate-id> (--read | --write) [--name tool] [--description text] [--target name-or-folder]
            [--project path] [--ergon-path path | --ergon-url url --ergon-from version]
            [--example '<arguments json>' --expect '<expected json>'] [--limit input=range]...
            [--check | --no-check] [--preview | --no-preview] [--dry-run] [--force]
  ergon remove <tool-name> [--project path] [--dry-run] [--force]
  ergon generate [--project path] [--dry-run] [--force]
  ergon list [--project path]
  ergon call <tool> [--arguments '<json>'] [--project path] [--binary path]
  ergon verify [--project path] [--tool name --arguments '<json>' --expected '<json>'] [--binary path]
               [--direct] [--repeat N] [--json]
  ergon catalog list
  ergon catalog register <app binary> [app arguments...]
  ergon catalog allow <app-id> [--writes] [--only tool]...
  ergon catalog deny <app-id>
  ergon catalog mcp

  scan      Read Swift sources (files only: nothing is compiled, run, or uploaded) and list functions,
            methods, computed properties, and App Intents that could become MCP tools.
  add       Select a candidate in ergon.json and regenerate the binding. You must say --read or --write.
            --limit bounds one input, advertised in its schema and checked before the app's code runs:
              number=1...10, number=1..., number=...10  value range (Int, Double)
              title=1...80                               length in characters (String)
              unit='hours|minutes'                       allowed values (String, String enum)
              tags=...10                                 most items (arrays)
              number=none                                removes the limit
            --check calls the app's own ErgonCheck<Tool> conformance first, for bounds that depend on
            app state. --preview lets a write's ErgonPreview<Tool> conformance write the approval sheet.
  remove    Drop a tool from ergon.json and regenerate. Removing the last one undoes the entry change.
  generate  Rebuild generated files from ergon.json and the current sources.
  list      Show the selected tools.
  call      Run one read through the built app's `mcp` over stdio and print its structuredContent,
            with the `ergon add ... --expect` command that records it as the example.
  verify    Call each tool through a real Codex client (an isolated `codex app-server`) and compare
            the result with the expected JSON. --direct speaks MCP to the app itself instead.

  catalog   The apps on this Mac that a client may reach through one MCP entry.
            register  runs `<binary> mcp [app arguments] --register`; the app writes its own entry.
                      Apps built with Ergon also register themselves when they launch.
            allow     lets `catalog mcp` serve the app's registered reads (and writes with --writes),
                      or only the named tools. New apps are not allowed until you run this.
            deny      removes the app's grant. Its next call fails.
            mcp       one stdio MCP server for every allowed app. Tools are named <app-id>__<tool>.
                      Each call goes to that app's own `mcp`, which checks its inputs and asks in
                      the app before a write. Configure your client with this one entry.
            The catalog lives in ~/Library/Application Support/Ergon/Catalog, or $ERGON_CATALOG_DIR.

Every change is printed as a diff before it is written. --dry-run stops after the diff.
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
let repeatable: Set<String> = ["--limit", "--only"]

func parse(_ arguments: [String], flags: Set<String>, values: Set<String>) -> Options {
    var options = Options()
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if flags.contains(argument) {
            options.flags.insert(argument)
        } else if values.contains(argument) {
            guard index + 1 < arguments.count else { fail("\(argument) needs a value\n\n" + usage, code: 64) }
            if repeatable.contains(argument) { options.lists[argument, default: []].append(arguments[index + 1]) }
            else { options.values[argument] = arguments[index + 1] }
            index += 1
        } else if argument.hasPrefix("--") {
            fail("unknown option \(argument)\n\n" + usage, code: 64)
        } else {
            options.positional.append(argument)
        }
        index += 1
    }
    return options
}

func runScan(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--include-tests"], values: [])
    guard options.positional.count <= 1 else { fail("only one path is accepted\n\n" + usage, code: 64) }
    var scanOptions = ScanOptions()
    scanOptions.includeTests = options.flags.contains("--include-tests")
    let started = Date()
    do {
        let report = try ErgonScanner.scan(root: options.positional.first ?? FileManager.default.currentDirectoryPath, options: scanOptions)
        if options.flags.contains("--json") {
            print(try ReportRenderer.json(report))
        } else {
            print(ReportRenderer.table(report))
            print(String(format: "Scan took %.2f s.", Date().timeIntervalSince(started)))
        }
    } catch let error as ScanError {
        fail(error.description, code: 66)
    } catch {
        fail("scan failed: \(error)", code: 70)
    }
}

/// Print every diff, then write unless --dry-run.
func applyPlan(_ workspace: Workspace, _ manifest: ErgonManifest, options: Options) throws -> Bool {
    let changes = try workspace.plan(manifest, force: options.flags.contains("--force"))
    if changes.isEmpty {
        print("No changes. The project already matches ergon.json.")
        return false
    }
    for change in changes {
        if let note = change.note { print("# \(change.path): \(note)") }
        print(change.diff, terminator: "")
    }
    if options.flags.contains("--dry-run") {
        print("Dry run: \(changes.count) file(s) would change. Nothing was written.")
        return false
    }
    try workspace.apply(changes, manifest: manifest)
    print("Wrote \(changes.count) file(s): \(changes.map(\.path).joined(separator: ", "))")
    return true
}

func nextSteps(_ workspace: Workspace, _ manifest: ErgonManifest) {
    print("")
    print("Next:")
    let binary: String
    if manifest.target.kind == .swiftpm, let name = manifest.target.name {
        binary = workspace.root + "/.build/debug/" + name
        print("  swift build --package-path \(workspace.root)")
    } else {
        binary = "<path to \(manifest.app).app>/Contents/MacOS/\(manifest.app)"
        print("  One time in Xcode: File > Add Package Dependencies..., enter \(manifest.ergon.url ?? manifest.ergon.path ?? "https://github.com/EfeDurmaz16/ergon.git"),")
        print("  then add the ErgonMCP library to the app target. Generated files are in \(manifest.target.path).")
        print("  Build the app in Xcode.")
    }
    print("  \(binary) mcp --check")
    print("  ergon call <tool> --arguments '{...}'   (shows the real result to paste into --expect)")
    print("  ergon verify")
    print("")
    print("Receipts go to \(manifest.receiptsFolder)/receipts.jsonl, or $ERGON_RECEIPTS_DIR when set. They hold digests only, never arguments or results.")
    print("")
    let client = clientConfigName(manifest.app)
    print("Claude Desktop (claude_desktop_config.json, under \"mcpServers\"):")
    print("  \"\(client)\": { \"command\": \"\(binary)\", \"args\": [\"mcp\"] }")
    print("Codex (~/.codex/config.toml):")
    print("  [mcp_servers.\(client)]")
    print("  command = \"\(binary)\"")
    print("  args = [\"mcp\"]")
    print("  startup_timeout_sec = 30")
    print("Or one entry for every app: configure `ergon catalog mcp` once, then")
    print("  ergon catalog register \(binary)")
    if !manifest.actions.filter({ $0.effect == .write }).isEmpty {
        print("")
        print("Writes run in the open app: `\(manifest.app) mcp` relays to it and the app asks Approve or Deny in a sheet, or in a panel when it has no window.")
        print("When the app is closed, `mcp` serves reads only. A write fails with a message to open the app.")
    }
    let hooks = manifest.actions.flatMap { action -> [String] in
        let name = action.name.prefix(1).uppercased() + action.name.dropFirst()
        return (action.check == true ? ["ErgonCheck\(name)"] : []) + (action.preview == true ? ["ErgonPreview\(name)"] : [])
    }
    if !hooks.isEmpty {
        print("")
        print("Optional hooks declared in \(Workspace.actionsFile): \(hooks.joined(separator: ", ")).")
        print("Conform ErgonActions to them in your own file; the protocol comments show the signature.")
        for warning in workspace.missingHookWarnings(manifest) { print("warning: " + warning) }
    }
}

/// The `warning:` lines the built app's `mcp --check` prints for hooks it asks for but never
/// got, and whether a check is among them (the app then exits nonzero).
func builtHookWarnings(_ binary: String) -> (lines: [String], missingCheck: Bool) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["mcp", "--check"]
    var environment = ProcessInfo.processInfo.environment
    environment["ERGON_LOCAL"] = "1"
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = pipe
    do { try process.run() } catch { return ([], false) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("warning: ") }
    return (lines, process.terminationStatus == 65)
}

func runProjectCommand(_ command: String, _ arguments: [String]) {
    let options = parse(arguments, flags: ["--read", "--write", "--dry-run", "--force", "--check", "--no-check",
                                           "--preview", "--no-preview"],
                        values: ["--name", "--description", "--target", "--project", "--ergon-path", "--ergon-url", "--ergon-from",
                                 "--example", "--expect", "--limit"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        switch command {
        case "add":
            guard options.positional.count == 1 else { fail("ergon add takes one candidate id\n\n" + usage, code: 64) }
            if options.flags.contains("--read") && options.flags.contains("--write") { fail("Pass --read or --write, not both.", code: 64) }
            let effect: ErgonManifest.Action.Effect? = options.flags.contains("--read") ? .read : options.flags.contains("--write") ? .write : nil
            var example: ErgonManifest.VerifyExample?
            switch (options.values["--example"], options.values["--expect"]) {
            case (nil, nil): break
            case let (arguments?, expected?):
                example = .init(arguments: try parseJSON(arguments, "--example"), expected: try parseJSON(expected, "--expect"))
                guard case .object = example!.arguments else { fail("--example must be a JSON object of arguments.", code: 64) }
            default: fail("Pass --example and --expect together. To see the real result first, build and run `ergon call <tool> --arguments '<json>'`.", code: 64)
            }
            func toggle(_ on: String, _ off: String) -> Bool? {
                if options.flags.contains(on) && options.flags.contains(off) { fail("Pass \(on) or \(off), not both.", code: 64) }
                return options.flags.contains(on) ? true : options.flags.contains(off) ? false : nil
            }
            let manifest = try workspace.add(AddRequest(
                candidateID: options.positional[0], name: options.values["--name"], effect: effect,
                description: options.values["--description"], target: options.values["--target"],
                ergonPath: options.values["--ergon-path"], ergonURL: options.values["--ergon-url"],
                ergonFrom: options.values["--ergon-from"], example: example, limits: options.lists["--limit"] ?? [],
                check: toggle("--check", "--no-check"), preview: toggle("--preview", "--no-preview")))
            if try applyPlan(workspace, manifest, options: options) || !options.flags.contains("--dry-run") {
                nextSteps(workspace, manifest)
            }
        case "remove":
            guard options.positional.count == 1 else { fail("ergon remove takes one tool name\n\n" + usage, code: 64) }
            _ = try applyPlan(workspace, try workspace.remove(name: options.positional[0]), options: options)
        case "generate":
            guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root). Start with `ergon add`.") }
            _ = try applyPlan(workspace, manifest, options: options)
        case "list":
            guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root).") }
            if manifest.actions.isEmpty { print("No tools selected.") }
            for action in manifest.actions {
                print("\(action.name)\t\(action.effect.rawValue)\t\(action.id)\n\t\(action.description)")
                for (input, limit) in (action.limits ?? [:]).sorted(by: { $0.key < $1.key }) {
                    print("\tlimit \(input)=\(limitsSpec(limit))")
                }
                let hook = action.name.prefix(1).uppercased() + action.name.dropFirst()
                if action.check == true { print("\tcheck: ErgonCheck\(hook)") }
                if action.preview == true { print("\tpreview: ErgonPreview\(hook)") }
            }
        default:
            fail(usage, code: 64)
        }
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("\(command) failed: \(error)", code: 70)
    }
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
        binary = explicit
    } else if let manifest, manifest.target.kind == .swiftpm, let name = manifest.target.name {
        guard let bin = shell("/usr/bin/env", ["swift", "build", "--show-bin-path", "--package-path", workspace.root]) else {
            fail("`swift build --show-bin-path` failed in \(workspace.root).")
        }
        binary = bin + "/" + name
    } else {
        fail("Pass --binary <path to the built app executable>.", code: 64)
    }
    guard FileManager.default.isExecutableFile(atPath: binary) else {
        fail("No built app at \(binary). Build it first (swift build).")
    }
    return binary
}

func runCall(_ arguments: [String]) async {
    let options = parse(arguments, flags: [], values: ["--project", "--arguments", "--binary"])
    guard options.positional.count == 1 else { fail("ergon call takes one tool name\n\n" + usage, code: 64) }
    let tool = options.positional[0]
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()
        let callArguments = try parseJSON(options.values["--arguments"] ?? "{}", "--arguments")
        let binary = appBinary(options, workspace, manifest)
        let result = try await callDirect(command: [binary, "mcp"], tool: tool, arguments: callArguments)
        if let failure = result.failure { fail(failure.description) }
        guard let value = result.value else { fail("\(tool) returned no value.") }
        print(String(decoding: try value.encoded(), as: UTF8.self))
        for warning in result.warnings { FileHandle.standardError.write(Data("warning: \(warning)\n".utf8)) }
        if let action = manifest?.actions.first(where: { $0.name == tool }) {
            print("")
            print("Check the value is right, then record it (only ergon.json changes):")
            print("  " + recordExampleCommand(action, arguments: callArguments, value: value))
        }
        exit(0)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("call failed: \(error)", code: 70)
    }
}

func runVerify(_ arguments: [String]) async {
    let options = parse(arguments, flags: ["--direct", "--json"],
                        values: ["--project", "--tool", "--arguments", "--expected", "--binary", "--repeat"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()

        var cases: [VerifyCase] = []
        if let tool = options.values["--tool"] {
            guard let expected = options.values["--expected"] else { fail("--tool needs --expected '<json>'.", code: 64) }
            cases = [VerifyCase(tool: tool, arguments: try parseJSON(options.values["--arguments"] ?? "{}", "--arguments"),
                                expected: try parseJSON(expected, "--expected"))]
        } else {
            guard let manifest else { fail("No ergon.json in \(workspace.root). Pass --tool, --arguments, and --expected.") }
            let plan = VerifyPlan(manifest)
            for note in plan.notes { print(note) }
            cases = plan.cases
            guard !cases.isEmpty else { fail("Nothing to verify: no read has an example.") }
        }

        let binary = appBinary(options, workspace, manifest)
        let hooks = builtHookWarnings(binary)
        for line in hooks.lines { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        let command = [binary, "mcp"]
        let repeatCount = Int(options.values["--repeat"] ?? "0") ?? 0

        var results: [VerifyResult]
        var path: VerifyClient = options.flags.contains("--direct") ? .direct : .codex
        if path == .codex {
            do {
                results = try await verifyWithCodex(command: command, cases: cases, repeat: repeatCount)
            } catch let failure as VerifyFailure where failure.kind == .codexMissing {
                FileHandle.standardError.write(Data("Codex was not found, so this run speaks MCP directly. \(failure.message)\n".utf8))
                path = .direct
                results = try await verifyDirect(command: command, cases: cases, repeat: repeatCount)
            }
        } else {
            results = try await verifyDirect(command: command, cases: cases, repeat: repeatCount)
        }

        if options.flags.contains("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(results), as: UTF8.self))
        } else {
            let codexVersion = results.first?.codexVersion.map { " (\($0))" } ?? ""
            print("Path: \(path == .codex ? "Codex app-server" + codexVersion : "direct MCP over stdio, not a Codex verification")")
            print("Server: \(command.joined(separator: " "))")
            for result in results {
                let mark = result.verified ? "verified" : "FAILED"
                let actual = result.actual.map { (try? String(decoding: $0.encoded(), as: UTF8.self)) ?? "?" } ?? "-"
                let expected = (try? String(decoding: result.expected.encoded(), as: UTF8.self)) ?? "?"
                let arguments = (try? String(decoding: result.arguments.encoded(), as: UTF8.self)) ?? "?"
                print("\(mark)\t\(result.tool) \(arguments)\texpected \(expected)\tactual \(actual)\t[\(result.client.rawValue)]")
                if let failure = result.failure { print("\t\(failure.description)") }
                for warning in result.warnings { print("\twarning: \(warning)") }
            }
            let passed = results.filter(\.verified).count
            print("\(passed)/\(results.count) verified.")
        }
        if hooks.missingCheck {
            FileHandle.standardError.write(Data("A check ergon.json asks for is not in the app, so its bound is not enforced. See the warning above.\n".utf8))
        }
        exit(results.allSatisfy(\.verified) && !results.isEmpty && !hooks.missingCheck ? 0 : 1)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("verify failed: \(error)", code: 70)
    }
}

func runCatalog(_ arguments: [String]) async {
    guard let command = arguments.first else { fail(usage, code: 64) }
    let rest = Array(arguments.dropFirst())
    do {
        let store = try CatalogStore.standard()
        switch command {
        case "list":
            guard rest.isEmpty else { fail("ergon catalog list takes no arguments.", code: 64) }
            let (apps, problems) = store.entries()
            for problem in problems { FileHandle.standardError.write(Data("warning: \(problem)\n".utf8)) }
            print("Catalog: \(store.directory.path(percentEncoded: false))")
            if apps.isEmpty { print("No apps registered. Launch an app built with Ergon, or run `ergon catalog register <binary>`.") }
            for status in CatalogPolicy.status(entries: apps, list: try store.allowList()) {
                let state =
                    switch status.state {
                    case .allowed: "allowed"
                    case .notAllowed: "not allowed (ergon catalog allow \(status.entry.id))"
                    case .commandChanged: "re-registered with another command, not allowed until you allow it again"
                    }
                print("\(status.entry.id)\t\(status.entry.name)\t\(state)")
                print("\t\(status.entry.command.joined(separator: " "))")
                for tool in status.tools {
                    print("\t\(tool.name)\t\(tool.effect.rawValue)\t\(tool.allowed ? "allowed" : "-")")
                }
            }
        case "register":
            guard let given = rest.first, !given.hasPrefix("--") else {
                fail("ergon catalog register needs the app's binary path.", code: 64)
            }
            let binary = URL(filePath: given, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
            guard FileManager.default.isExecutableFile(atPath: binary) else { fail("No executable at \(binary).") }
            var environment = ProcessInfo.processInfo.environment
            environment["ERGON_CATALOG_DIR"] = store.directory.path(percentEncoded: false)
            let process = Process()
            process.executableURL = URL(filePath: binary)
            process.arguments = ["mcp"] + rest.dropFirst() + ["--register"]
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            print(output, terminator: "")
            guard process.terminationStatus == 0 else {
                fail("\(binary) mcp --register failed (status \(process.terminationStatus)). Rebuild it with the current Ergon.")
            }
            // The app prints "Registered <id> in <directory>" first.
            let id = output.split(separator: "\n").first(where: { $0.contains("egistered ") })?
                .split(separator: " ").dropFirst().first.map(String.init) ?? "<app-id>"
            print("Not allowed yet. Review the tools above, then run `ergon catalog allow \(id)`.")
        case "allow":
            let options = parse(Array(rest.dropFirst()), flags: ["--writes"], values: ["--only"])
            guard let id = rest.first, !id.hasPrefix("--"), options.positional.isEmpty else {
                fail("ergon catalog allow takes one app id.", code: 64)
            }
            let grant = try store.allow(
                id, writes: options.flags.contains("--writes"), only: Set(options.lists["--only"] ?? []))
            print("Allowed \(id): \(grant.command.joined(separator: " "))")
            for (name, effect) in grant.tools.sorted(by: { $0.key < $1.key }) {
                print("\t\(CatalogName.compose(app: id, tool: name) ?? name)\t\(effect.rawValue)")
            }
            if grant.tools.values.contains(.write) {
                print("Writes still ask in the app before they run.")
            }
        case "deny":
            guard rest.count == 1 else { fail("ergon catalog deny takes one app id.", code: 64) }
            print(try store.deny(rest[0]) ? "Denied \(rest[0])." : "\(rest[0]) was not allowed.")
        case "mcp":
            guard rest.isEmpty else { fail("ergon catalog mcp takes no arguments.", code: 64) }
            await CatalogServer.serve(store: store, environment: ProcessInfo.processInfo.environment)
            exit(0)
        default:
            fail(usage, code: 64)
        }
    } catch let error as CatalogError {
        fail(error.description)
    } catch {
        fail("catalog \(command) failed: \(error)", code: 70)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") { print(usage); exit(arguments.isEmpty ? 64 : 0) }
if arguments.first == "--version" { print("ergon \(ErgonScanner.version)"); exit(0) }
switch arguments[0] {
case "scan": runScan(Array(arguments.dropFirst()))
case "add", "remove", "generate", "list": runProjectCommand(arguments[0], Array(arguments.dropFirst()))
case "verify": await runVerify(Array(arguments.dropFirst()))
case "call": await runCall(Array(arguments.dropFirst()))
case "catalog": await runCatalog(Array(arguments.dropFirst()))
default: fail(usage, code: 64)
}
