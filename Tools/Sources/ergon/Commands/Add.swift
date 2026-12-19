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
    // The whole diff is for a review: a dry run, or when asked. A real run on an Xcode project
    // would otherwise print hundreds of lines and bury the next steps.
    let full = options.flags.contains("--dry-run") || options.flags.contains("--diff")
    for change in changes {
        if full {
            if let note = change.note { print("# \(change.path): \(note)") }
            print(change.diff, terminator: "")
        } else {
            print(changeSummary(change))
        }
    }
    if options.flags.contains("--dry-run") {
        print("Dry run: \(changes.count) file(s) would change. Nothing was written.")
        return false
    }
    try workspace.apply(changes, manifest: manifest)
    print("Wrote \(changes.count) file(s): \(changes.map(\.path).joined(separator: ", "))")
    if !full { print("For every changed line, run it with --diff, or look with git diff.") }
    return true
}

/// One line for one file: what happens to it, how many lines, and why.
func changeSummary(_ change: FileChange) -> String {
    var added = 0, removed = 0
    for line in change.diff.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("+"), !line.hasPrefix("+++") { added += 1 }
        if line.hasPrefix("-"), !line.hasPrefix("---") { removed += 1 }
    }
    let verb = change.old == nil ? "new    " : change.new == nil ? "removed" : "changed"
    let note = change.note.map { "  \($0)" } ?? ""
    return "  \(verb)  \(change.path)  +\(added) -\(removed)\(note)"
}

func nextSteps(_ workspace: Workspace, _ manifest: ErgonManifest) {
    print("")
    print("Next:")
    let binary: String
    if manifest.target.kind == .swiftpm, let name = manifest.target.name {
        binary = workspace.root + "/.build/debug/" + name
        print("  swift build --package-path \(workspace.root)")
    } else if let build = workspace.xcodeBuild(manifest), let built = workspace.xcodeBinary(manifest) {
        binary = built
        print("  \(build.command)")
        for note in build.notes { print("  (\(note))") }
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
    let deploymentNotes = workspace.deploymentNotes(manifest)
    if !deploymentNotes.isEmpty {
        print("")
        for line in deploymentNotes { print(line) }
    }
    let sandbox = workspace.xcodeSandboxNotes(manifest)
    if !sandbox.isEmpty {
        print("")
        for line in sandbox { print(line) }
    }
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
        print("The same write call with the same arguments within 10 minutes of a success is refused as a duplicate; a write with no arguments is repeatable. Change that per write with --exactly-once, --repeatable or --window; add --strong to also ask for Touch ID or the password.")
        for action in manifest.actions where action.effect == .write {
            for line in writeRuleLines(action) { print("  \(action.name) \(line)") }
        }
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

/// `--strong | --no-strong` and one of `--exactly-once | --repeatable | --window`, as `ergon add`
/// takes them. Absent flags are nil, so a re-add keeps what ergon.json has.
func writeRules(_ options: Options) -> (strong: Bool?, repeats: AddRequest.RepeatRule?) {
    if options.flags.contains("--strong") && options.flags.contains("--no-strong") {
        fail("Pass --strong or --no-strong, not both.", code: 64)
    }
    let strong: Bool? = options.flags.contains("--strong") ? true : options.flags.contains("--no-strong") ? false : nil
    let rules: [(String, AddRequest.RepeatRule)] = [
        ("--exactly-once", .exactlyOnce), ("--repeatable", .repeatable), ("--window", .window),
    ]
    let chosen = rules.filter { options.flags.contains($0.0) }
    if chosen.count > 1 {
        fail("Pass one of --exactly-once, --repeatable and --window, not \(chosen.map(\.0).joined(separator: " and ")).", code: 64)
    }
    return (strong, chosen.first?.1)
}

/// One line per write rule that differs from the default, for `ergon list` and the next steps.
func writeRuleLines(_ action: ErgonManifest.Action) -> [String] {
    var lines: [String] = []
    if action.strong == true { lines.append("strong: asks for Touch ID or the password after the prompt") }
    switch action.repeats {
    case .exactlyOnce?: lines.append("repeats: exactly once, the same arguments never run twice")
    case .repeatable? where action.repeatsInferred == true:
        lines.append("repeats: repeatable, every approved call runs. It takes no arguments, so the same call twice is normal; --window refuses a repeat for 10 minutes")
    case .repeatable?: lines.append("repeats: repeatable, every approved call runs")
    case nil: break
    }
    return lines
}

/// A candidate id as `ergon scan` printed it in the current folder, made relative to the root.
/// With `--project Mail/Mail.xcodeproj` the root is Mail, so `Mail/Mail/Inbox.swift#...` from a
/// scan of the workspace folder is `Mail/Inbox.swift#...` there.
func idUnderRoot(_ id: String, _ workspace: Workspace) -> String {
    guard let resolved = realpath(FileManager.default.currentDirectoryPath, nil) else { return id }
    defer { free(resolved) }
    return idUnderRoot(id, root: workspace.root, here: String(cString: resolved))
}

func idUnderRoot(_ id: String, root: String, here: String) -> String {
    guard root.hasPrefix(here + "/") else { return id }
    let prefix = String(root.dropFirst(here.count + 1)) + "/"
    return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
}

func runProjectCommand(_ command: String, _ arguments: [String]) {
    let options = parse(arguments, flags: ["--read", "--write", "--dry-run", "--force", "--check", "--no-check",
                                           "--preview", "--no-preview", "--strong", "--no-strong", "--exactly-once",
                                           "--repeatable", "--window", "--marked", "--show-changes", "--no-show-changes", "--accept-effect", "--diff",
                                           "--read-context", "--no-read-context", "--needs-app", "--no-needs-app", "--all", "--yes", "--keep-catalog"],
                        values: ["--name", "--description", "--describe", "--target", "--scheme", "--configuration", "--project", "--ergon-path", "--ergon-url", "--ergon-from",
                                 "--ergon-branch", "--example", "--expect", "--limit", "--receiver", "--context", "--about", "--prompt", "--call-limits"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        switch command {
        case "add":
            if options.flags.contains("--marked") { return try runMarkedAdd(workspace, options: options) }
            if options.positional.isEmpty { return try runInteractiveAdd(workspace, options: options) }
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
            let rules = writeRules(options)
            var request = AddRequest(
                candidateID: idUnderRoot(options.positional[0], workspace), name: options.values["--name"], effect: effect,
                description: options.values["--describe"] ?? options.values["--description"], target: options.values["--target"],
                ergonPath: options.values["--ergon-path"], ergonURL: options.values["--ergon-url"],
                ergonFrom: options.values["--ergon-from"], ergonBranch: options.values["--ergon-branch"], example: example, limits: options.lists["--limit"] ?? [],
                check: toggle("--check", "--no-check"), preview: toggle("--preview", "--no-preview"),
                strong: rules.strong, repeats: rules.repeats,
                receiver: options.values["--receiver"], context: options.values["--context"],
                showChanges: toggle("--show-changes", "--no-show-changes"),
                readContext: toggle("--read-context", "--no-read-context"))
            request.scheme = options.values["--scheme"]
            request.configuration = options.values["--configuration"]
            request.needsApp = toggle("--needs-app", "--no-needs-app")
            request.acceptEffect = options.flags.contains("--accept-effect")
            request.about = options.values["--about"]
            request.callLimits = options.values["--call-limits"]
            request.prompt = options.values["--prompt"]
            let (manifest, proposed) = try workspace.addReporting(request)
            if let proposed {
                // Shown so the developer can accept it by doing nothing, or replace it.
                print("description  \(proposed)")
                print("             Built from the declaration, because the source has no text a model could choose this tool by.")
                print("             It is stored in ergon.json; your source is not changed. To write your own:")
                print("             ergon add \(ReportRenderer.shellQuoted(request.candidateID)) \(effect == .write ? "--write" : "--read") --describe \"...\"")
                print("")
            }
            if let added = manifest.actions.first(where: { $0.id == request.candidateID }) {
                // One line, because it is about where the tool runs.
                if added.needsRunningApp {
                    print("\(added.name) is served by the running \(manifest.app) app only. "
                        + "While \(manifest.app) is closed the call fails with app_not_running and nothing runs.")
                    if request.needsApp == nil, added.needsApp == true, added.receiver == nil,
                        let live = (try? workspace.scan(manifest))?.candidates.first(where: { $0.id == added.id })?.readsLiveState, !live.isEmpty {
                        print("  Marked because it reads \(live.prefix(3).joined(separator: ", ")), which only the running app has. "
                            + "If the answer is the same in any process, add it again with --no-needs-app.")
                    }
                } else if request.needsApp == nil,
                    let object = try? workspace.scan(manifest).candidates.first(where: { $0.id == added.id }).flatMap(Workspace.appOwnedObject) {
                    print("\(added.name) runs on \(object). While \(manifest.app) is closed, `\(manifest.app) mcp` answers from an object of its own. "
                        + "If \(object) holds what the running app has in memory, add it again with --needs-app.")
                }
            }
            for line in try workspace.unattachedLiveModels(manifest) { print(line) }
            if try applyPlan(workspace, manifest, options: options) || !options.flags.contains("--dry-run") {
                nextSteps(workspace, manifest)
            }
        case "remove":
            if options.flags.contains("--all") {
                guard options.positional.isEmpty else { fail("ergon remove --all takes no tool name: it removes every tool and Ergon itself.", code: 64) }
                try removeAll(workspace, options: options)
                return
            }
            guard options.positional.count == 1 else { fail("ergon remove takes one tool name\n\n" + usage, code: 64) }
            let left = try workspace.remove(name: options.positional[0])
            _ = try applyPlan(workspace, left, options: options)
            // The last tool takes the package out; a pin of it can stay in Package.resolved.
            if left.actions.isEmpty, !options.flags.contains("--dry-run") {
                for line in workspace.ergonPinNotes(left) { print("Left as it is: " + line) }
            }
        case "generate":
            guard var manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root). Start with `ergon add`.") }
            if let about = options.values["--about"] { manifest.about = try Workspace.aboutText(about) }
            if let limits = options.values["--call-limits"] {
                manifest.callLimits = try Workspace.callLimits(limits, existing: manifest.callLimits)
            }
            _ = try applyPlan(workspace, manifest, options: options)
        case "list":
            guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root).") }
            if manifest.actions.isEmpty { print("No tools selected.") }
            if let about = manifest.about { print("about: \(about)") }
            if manifest.callLimits != nil { print("call limits: \(ErgonManifest.CallLimits.described(manifest.callLimits))") }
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
                if action.showChanges == true { print("\tpreview: shows what would change") }
                if action.needsRunningApp {
                    print("\tneeds the running app: with \(manifest.app) closed the call fails with app_not_running and nothing runs")
                }
                if action.readContext == true { print("\tread: \(action.name)Context returns what it is pinned to") }
                for line in writeRuleLines(action) { print("\t" + line) }
                if let accepted = action.acceptedEffects, action.effect == .read {
                    print("\taccepted effect hints: " + accepted.joined(separator: ", "))
                }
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
