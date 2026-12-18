import ErgonAdd
import ErgonDescribe
import ErgonScan
import Foundation

/// The client named by `--with`, checked: model commands never run in CI, and a client that is
/// missing or signed out stops the command with what to do about it.
func modelClient(_ options: Options, command: String) -> CLIModelClient {
    if let refusal = ModelUse.refusal() { fail(refusal, code: 64) }
    guard let named = options.values["--with"] else {
        fail("\(command) asks a model through your own command line login. Say which: --with codex or --with claude.", code: 64)
    }
    guard let kind = CLIModelClient.Kind(rawValue: named) else { fail("--with takes codex or claude, not \(named).", code: 64) }
    let client = CLIModelClient(kind)
    if let problem = client.unavailable() { fail(problem) }
    return client
}

/// `ergon describe <tool or candidate id> --with codex|claude [--accept] [--project path]`
func runDescribe(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--accept", "--dry-run", "--diff", "--force"], values: ["--with", "--project"])
    guard options.positional.count == 1 else { fail("ergon describe takes one tool name or candidate id\n\n" + usage, code: 64) }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()
        let wanted = options.positional[0]
        let action = manifest?.actions.first { $0.name == wanted || $0.id == wanted }
        let report = try manifest.map { try workspace.scan($0) } ?? ErgonScanner.scan(root: workspace.root)
        guard let candidate = report.candidates.first(where: { $0.id == (action?.id ?? wanted) }) else {
            fail("No tool or candidate named \(wanted). `ergon list` shows tools, `ergon scan` shows candidate ids.")
        }
        guard candidate.binding.status == .bindable else { fail("\(candidate.id) is not bindable, so it cannot be a tool. `ergon scan` says why.") }
        let client = modelClient(options, command: "ergon describe")

        print("Asking \(client.name) for a draft. It is sent the declaration, doc comment, body and callers of \(candidate.qualifiedName), from your source files.")
        let (context, draft) = try DescriptionDraft.draft(for: candidate, root: workspace.root, client: client)
        print("")
        print("declaration            \(context.declaration)")
        print("                       \(context.location), \(context.callers.count) caller\(context.callers.count == 1 ? "" : "s") shown to the model")
        if let action { print("stored now             \(action.description)") }
        print("from the declaration   \(context.fromDeclaration)")
        print("draft by \(client.name.padding(toLength: 13, withPad: " ", startingAt: 0)) \(draft)")
        print("")
        print("A model wrote the draft. Read it against the code: keep it only if every claim is true.")

        let effect = action?.effect == .write ? "--write" : action == nil && !candidate.effectHints.isEmpty ? "--write" : "--read"
        let addLine = "ergon add \(ReportRenderer.shellQuoted(candidate.id)) \(effect) --describe \(ReportRenderer.shellQuoted(draft))"
        guard let action, let manifest else {
            // Not a tool yet: nothing to store. The line adds it with this text.
            print("This candidate is not a tool yet. To add it with the draft:")
            print("  " + addLine)
            return
        }
        if options.flags.contains("--dry-run") {
            print("Nothing stored (--dry-run). To store it:")
            print("  " + addLine)
            return
        }
        var accepted = options.flags.contains("--accept")
        if !accepted {
            guard isatty(fileno(stdin)) != 0 else {
                print("Nothing stored: nobody is here to accept it. To store it:")
                print("  " + addLine)
                return
            }
            print("Store the draft as \(action.name)'s description in ergon.json? Your source is not changed. [y/N] ", terminator: "")
            accepted = ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased())
        }
        guard accepted else {
            print("Nothing stored.")
            return
        }
        _ = manifest
        var request = AddRequest(candidateID: candidate.id, effect: action.effect)
        request.description = draft
        let updated = try workspace.add(request)
        _ = try applyPlan(workspace, updated, options: options)
        print("Stored. `ergon list` shows it; `ergon verify --selection --with \(client.name)` checks that a model picks the tool.")
    } catch let error as ModelClientError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
}

/// `ergon verify --selection --with codex|claude [--repeat N]`. Never returns.
func runVerifySelection(_ options: Options, _ workspace: Workspace, _ manifest: ErgonManifest?) -> Never {
    guard let manifest, !manifest.actions.isEmpty else { fail("No tools in ergon.json to check.") }
    let client = modelClient(options, command: "ergon verify --selection")
    let real = options.flags.contains("--real")
    if real, client.kind != .codex { fail("--real runs through Codex only for now: --with codex.", code: 64) }
    let tries = min(max(Int(options.values["--repeat"] ?? "1") ?? 1, 1), 10)
    let candidates = (try? workspace.scan(manifest))?.candidates ?? []
    let cards = manifest.actions.map { action -> ToolCard in
        let candidate = candidates.first { $0.id == action.id }
        let notes = candidate.map { Descriptions.text(for: $0).parameters } ?? [:]
        let inputs = (candidate?.binding.inputs ?? []).filter { $0.name != "self" }.map { input in
            "\(input.name): \(Descriptions.typeWords(input.type))" + (notes[input.name].map { ". " + $0 } ?? "")
        }
        return ToolCard(name: action.name, description: action.description, inputs: inputs, writes: action.effect == .write)
    }
    let requests = manifest.actions.compactMap { action in action.prompt.map { (tool: action.name, prompt: $0) } }
    let unasked = manifest.actions.filter { $0.prompt == nil }.map(\.name)
    guard !requests.isEmpty else {
        fail("No tool has a request to check. Add one per tool: ergon add <id> --read|--write --prompt \"what a person would type\"")
    }
    if real, let codex = client.executable {
        // The app's own server, as built. Reads run in it; writes are listed and cannot run.
        var run = RealSelection(codex: codex, command: [appBinary(options, workspace, manifest), "mcp"])
        run.extra = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
        print("Running \(client.name) \(requests.count * tries) time\(requests.count * tries == 1 ? "" : "s") against \(manifest.app)'s own MCP server, in empty home, catalog and receipts folders.")
        print("Each run stops when the wanted tool or any write is called. Reads run in that server; writes are listed, cannot run there and are never approved.")
        let results = Selection.checkCalls(tools: manifest.actions.map(\.name),
                                           writes: Set(manifest.actions.filter { $0.effect == .write }.map(\.name)), requests: requests, run: run, tries: tries, atOnce: 3)
        print(Selection.render(results, unasked: unasked, client: client.name, real: true))
        exit(results.allSatisfy(\.passed) ? 0 : 1)
    }
    print("Asking \(client.name) \(requests.count * tries) time\(requests.count * tries == 1 ? "" : "s"). It is sent tool names, descriptions and inputs, and your requests. No tool is called.")
    let results = Selection.check(app: manifest.app, tools: cards, requests: requests, client: client, tries: tries, atOnce: 4)
    print(Selection.render(results, unasked: unasked, client: client.name))
    exit(results.allSatisfy(\.passed) ? 0 : 1)
}
