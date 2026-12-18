import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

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
    } else if let command = workspace.xcodeBuildCommand(manifest), let built = workspace.xcodeBinary(manifest) {
        binary = built
        print("  \(command)")
        print("  (Add your usual signing flags if the target signs with a team.)")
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
    print("Receipts go to \(manifest.receiptsFolder)/receipts.jsonl, or $ERGON_RECEIPTS_DIR when set. They hold keyed digests, not argument or result text; the key is receipts.jsonl.key in the same folder.")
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
    if manifest.actions.contains(where: { $0.receiver != nil }) {
        print("")
        print("Actions with --receiver run on the live object the user is working in, found again on every call. With no document or window open, the call fails with a message to open one.")
        if manifest.actions.contains(where: { $0.receiver == .hook }) {
            print("--receiver hook: conform ErgonActions to the ErgonReceiver<Type> protocol in \(Workspace.actionsFile). Until then every such call fails, and `mcp --check` says so.")
        }
    }
    if manifest.actions.contains(where: { $0.context != nil }) {
        print("Writes with --context selection are pinned to the document, text and selection shown in the approval prompt. If any of them changed before the write runs, nothing is written and the client gets context_changed.")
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
func runProjectCommand(_ command: String, _ arguments: [String]) {
    let options = parse(arguments, flags: ["--read", "--write", "--dry-run", "--force", "--check", "--no-check",
                                           "--preview", "--no-preview"],
                        values: ["--name", "--description", "--target", "--project", "--ergon-path", "--ergon-url", "--ergon-from",
                                 "--example", "--expect", "--limit", "--receiver", "--context"])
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
                check: toggle("--check", "--no-check"), preview: toggle("--preview", "--no-preview"),
                receiver: options.values["--receiver"], context: options.values["--context"]))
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
                if let receiver = action.receiver { print("\treceiver: \(receiver.rawValue)") }
                if let context = action.context { print("\tcontext: \(context.rawValue)") }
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
