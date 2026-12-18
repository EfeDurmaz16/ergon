import ErgonAdd
import ErgonCatalog
import Foundation

// States that come from choices rather than from a broken setup: where the Ergon package comes
// from, what the user switched off in the app, which client a catalog grant is for, the rules a
// write carries and the live object an action runs on. Each one makes a call fail or behave in a
// way that looks like a bug until it has a name.

extension Doctor {
    static let policyIDs = [
        "dependency_local_path", "dependency_checkout_missing",
        "access_off", "access_unreadable", "access_action_off",
        "catalog_client_only", "catalog_writes_not_allowed", "catalog_tools_not_allowed",
        "catalog_client_narrower", "catalog_no_launch",
        "example_missing", "call_limits", "write_repeatable", "write_not_pinned", "strong_unavailable",
        "receiver_hook_missing", "live_object_needs_app",
    ]

    // MARK: Where the Ergon package comes from

    static func checkDependency(_ workspace: Workspace, manifest: ErgonManifest) -> [Finding] {
        guard let path = manifest.ergon.path else {
            return [Finding("dependency", .ok, "Ergon package", manifest.ergon.summary)]
        }
        let absolute = path.hasPrefix("/") ? path : workspace.root + "/" + path
        let upgrade = "ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main"
        guard FileManager.default.fileExists(atPath: absolute + "/Package.swift") else {
            return [Finding("dependency_checkout_missing", .failure, "Ergon package",
                            "ergon.json points at a local checkout that is not there: \(path). The app does not build.",
                            fix: upgrade)]
        }
        // Fine while one person works on one Mac, and the quickstart sets it up this way. It breaks
        // once the project has the CI job, which has no such folder.
        var folder = workspace.root
        var hasWorkflow = false
        while true {
            if FileManager.default.fileExists(atPath: folder + "/.github/workflows/ergon.yml") { hasWorkflow = true; break }
            if FileManager.default.fileExists(atPath: folder + "/.git") { break }
            let parent = (folder as NSString).deletingLastPathComponent
            if parent == folder || parent.isEmpty { break }
            folder = parent
        }
        guard hasWorkflow else {
            return [Finding("dependency_local_path", .ok, "Ergon package",
                            "A local checkout: \(path). Fine on this Mac. Before CI or another Mac builds the app: \(upgrade)")]
        }
        return [Finding("dependency_local_path", .warning, "Ergon package",
                        "A local checkout: \(path). The CI job in .github/workflows/ergon.yml has no such folder, so its build step fails.",
                        fix: upgrade)]
    }

    // MARK: The switches in the app's AI access pane

    /// The folder the app's servers keep `access.json` and the receipt log in. Mirrors
    /// `AccessSettings.directory` in ErgonCore.
    static func accessFile(app: String, environment: ClientEnvironment) -> URL {
        if let folder = environment.variables["ERGON_RECEIPTS_DIR"], !folder.isEmpty {
            return URL(fileURLWithPath: folder, isDirectory: true).appending(path: "access.json")
        }
        let safe = app.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return environment.home.appending(path: "Library/Application Support/\(safe.isEmpty ? "App" : safe)/Ergon/access.json")
    }

    private struct AccessFile: Decodable {
        var enabled: Bool
        var disabledActions: [String]?
    }

    static func checkAccess(manifest: ErgonManifest, inputs: DoctorInputs) -> [Finding] {
        let file = accessFile(app: manifest.app, environment: inputs.environment)
        let path = file.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return [Finding("access", .ok, "access switches", "Never changed in \(manifest.app), so every exposed action is on.")]
        }
        guard let data = try? Data(contentsOf: file), let access = try? JSONDecoder().decode(AccessFile.self, from: data) else {
            return [Finding("access_unreadable", .failure, "access switches",
                            "\(path) cannot be read, and the app then refuses every call.",
                            fix: "Delete the file (a missing file means everything exposed is on), or flip a switch in \(manifest.app)'s AI access settings to rewrite it.")]
        }
        guard access.enabled else {
            return [Finding("access_off", .failure, "access switches",
                            "AI access is turned off in \(manifest.app). No tool is listed and every call is refused.",
                            fix: "Turn it on in \(manifest.app)'s AI access settings, or delete \(path).")]
        }
        let names = Set(manifest.actions.map(\.name))
        let off = (access.disabledActions ?? []).filter(names.contains).sorted()
        guard off.isEmpty else {
            return [Finding("access_action_off", .warning, "access switches",
                            "Turned off in \(manifest.app)'s settings: \(off.joined(separator: ", ")). Clients do not see them, and a call fails.",
                            fix: "Turn them on in \(manifest.app)'s AI access settings.")]
        }
        return [Finding("access", .ok, "access switches", "AI access is on for all \(names.count) action(s).")]
    }

    // MARK: Catalog grants, per client

    /// What the grants of an allowed app leave out. `status.state` is `.allowed`.
    static func checkGrants(_ status: AppStatus, manifest: ErgonManifest) -> [Finding] {
        let id = status.entry.id
        let any = AppStatus.anyClient
        var findings: [Finding] = []
        let clients = Set(status.tools.flatMap(\.allowedFor)).subtracting([any]).sorted()
        let everyone = status.tools.contains { $0.allowedFor.contains(any) }

        if !everyone, !clients.isEmpty {
            findings.append(Finding("catalog_client_only", .warning, "catalog",
                                    "\(id) is allowed for \(clients.joined(separator: ", ")) only. Any other client gets none of its tools from the catalog.",
                                    fix: "ergon catalog allow \(id)"))
        }
        let closed = status.tools.filter { $0.allowedFor.isEmpty }
        let closedWrites = closed.filter { $0.effect == .write }.map(\.name)
        let closedReads = closed.filter { $0.effect == .read }.map(\.name)
        if !closedWrites.isEmpty {
            findings.append(Finding("catalog_writes_not_allowed", .warning, "catalog",
                                    "No grant covers the write(s) \(closedWrites.joined(separator: ", ")), so the catalog does not list them.",
                                    fix: "ergon catalog allow \(id) --writes"))
        }
        if !closedReads.isEmpty {
            findings.append(Finding("catalog_tools_not_allowed", .warning, "catalog",
                                    "No grant covers \(closedReads.joined(separator: ", ")): added to the app after the grant, or left out with --only.",
                                    fix: "ergon catalog allow \(id)"))
        }
        // A client's own grant replaces the every-client grant for that client. It does not add to it.
        for client in clients where everyone {
            let lost = status.tools.filter { $0.allowedFor.contains(any) && !$0.allowedFor.contains(client) }.map(\.name)
            guard !lost.isEmpty else { continue }
            let writes = status.tools.contains { $0.effect == .write && lost.contains($0.name) }
            findings.append(Finding("catalog_client_narrower", .warning, "catalog",
                                    "\(client) has its own grant, which replaces the every-client grant for it: \(client) does not get \(lost.joined(separator: ", ")).",
                                    fix: "ergon catalog allow \(id) --client \(client)\(writes ? " --writes" : ""), or ergon catalog deny \(id) --client \(client) to fall back to the every-client grant"))
        }
        let openWrites = status.tools.contains { $0.effect == .write && !$0.allowedFor.isEmpty }
        if openWrites, status.entry.launchTarget != nil, status.launchFor.isEmpty {
            findings.append(Finding("catalog_no_launch", .warning, "catalog",
                                    "A write through the catalog is refused while \(manifest.app) is closed: no grant lets the catalog open it.",
                                    fix: "ergon catalog allow \(id) --writes --launch, or open \(manifest.app) before the call"))
        }
        return findings
    }

    // MARK: Examples, write rules and live objects

    static func checkActions(_ workspace: Workspace, manifest: ErgonManifest, appOpen: Bool, inputs: DoctorInputs) -> [Finding] {
        var findings: [Finding] = []
        let reads = manifest.actions.filter { $0.effect == .read }
        let writes = manifest.actions.filter { $0.effect == .write }

        findings.append(Finding("call_limits", .ok, "call limits",
                                ErgonManifest.CallLimits.described(manifest.callLimits)
                                    + (manifest.callLimits == nil ? " (the standard)." : " (set in ergon.json).")
                                    + " A client over the limit gets rate_limited with the seconds to wait."))

        let unchecked = reads.filter { $0.verify == nil }
        if !unchecked.isEmpty {
            findings.append(Finding("example_missing", .warning, "examples",
                                    "\(unchecked.map(\.name).joined(separator: ", ")) \(unchecked.count == 1 ? "has" : "have") no example, so ergon verify and CI do not check \(unchecked.count == 1 ? "it" : "them").",
                                    fix: "ergon call \(unchecked[0].name) prints the result and the ergon add line that records it."))
        }

        if !writes.isEmpty {
            let rules = writes.map { action -> String in
                var parts = [action.strong == true ? "asks in the app, then Touch ID or password" : "asks in the app"]
                switch action.repeats {
                case .exactlyOnce?: parts.append("the same arguments never run twice")
                case .repeatable?: parts.append("every approved call runs")
                case nil: parts.append("a repeat within 10 minutes is refused")
                }
                if action.context == .selection { parts.append("pinned to the approved selection") }
                return "\(action.name): " + parts.joined(separator: ", ")
            }
            findings.append(Finding("write_rules", .ok, "write rules", rules.joined(separator: "; ")
                                    + ". ergon verify --writes checks the built app states the same."))
        }
        // A write with no arguments is repeatable by default (`ergon add` chose it): no warning.
        for action in writes where action.repeats == .repeatable && action.repeatsInferred != true {
            findings.append(Finding("write_repeatable", .warning, "write rules",
                                    "\(action.name) is repeatable: a client that retries after a timeout runs it a second time once the user approves again.",
                                    fix: "If a second run would do harm: ergon add '\(action.id)' --write --window (or --exactly-once)"))
        }
        // A hint, not a warning: only the developer knows whether the write acts on a selection.
        // "Create a new note" on a live object is right without pinning.
        let unpinned = writes.filter { $0.receiver != nil && $0.context == nil }.map(\.name)
        if !unpinned.isEmpty {
            findings.append(Finding("write_not_pinned", .ok, "write rules",
                                    "Hint: \(unpinned.joined(separator: ", ")) \(unpinned.count == 1 ? "runs" : "run") on the document or window in front at approval. "
                                        + "That is right for a write that does not act on a selection. If it acts on the selected text or rows, pin it: ergon add <id> --write --context selection"))
        }
        let strong = writes.filter { $0.strong == true }.map(\.name)
        if !strong.isEmpty, let available = inputs.deviceOwnerAvailable, !available() {
            findings.append(Finding("strong_unavailable", .failure, "write rules",
                                    "\(strong.joined(separator: ", ")) need Touch ID or the account password after the prompt, and this Mac has neither set up. They are refused.",
                                    fix: "Set a login password in System Settings, or ergon add <id> --write --no-strong"))
        }

        // Live objects: a document, window or view the action finds on each call.
        let live = manifest.actions.filter { $0.receiver != nil }
        if !live.isEmpty {
            let hooks = live.filter { $0.receiver == .hook }
            if !hooks.isEmpty {
                let missing = missingReceiverHooks(workspace, manifest: manifest)
                if !missing.isEmpty {
                    findings.append(Finding("receiver_hook_missing", .failure, "live objects",
                                            "No Swift file conforms ErgonActions to \(missing.joined(separator: ", ")), which --receiver hook generated. The app does not build, or the action has no object to run on.",
                                            fix: "Add `extension ErgonActions: \(missing[0]) { ... }` and return the object, or run ergon add <id> --receiver current"))
                }
            }
            if !appOpen {
                findings.append(Finding("live_object_needs_app", .warning, "live objects",
                                        "\(live.map(\.name).joined(separator: ", ")) run\(live.count == 1 ? "s" : "") on an object of the open app (a document, window or view). \(manifest.app) is not open, so there is none.",
                                        fix: "Open \(manifest.app) with a document or window in front."))
            }
        }
        return findings
    }

    /// `ErgonReceiver<Type>` protocols the generated file declares that no hand-written file names.
    private static func missingReceiverHooks(_ workspace: Workspace, manifest: ErgonManifest) -> [String] {
        let generated = workspace.root + "/" + manifest.target.path + "/" + Workspace.actionsFile
        guard let text = try? String(contentsOfFile: generated, encoding: .utf8),
              let pattern = try? NSRegularExpression(pattern: "\\bprotocol\\s+(ErgonReceiver[A-Za-z0-9_]+)") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        let wanted = Set(pattern.matches(in: text, range: range).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } })
        guard !wanted.isEmpty else { return [] }
        var sources = ""
        let skipped: Set<String> = [".build", ".git", "DerivedData", ".swiftpm"]
        let files = FileManager.default.enumerator(atPath: workspace.root)
        while let relative = files?.nextObject() as? String {
            if skipped.contains((relative as NSString).lastPathComponent) { files?.skipDescendants(); continue }
            guard relative.hasSuffix(".swift"), !relative.hasSuffix(".generated.swift"),
                  let file = try? String(contentsOfFile: workspace.root + "/" + relative, encoding: .utf8) else { continue }
            sources += file + "\n"
        }
        return wanted.filter { sources.range(of: "\\b\($0)\\b", options: .regularExpression) == nil }.sorted()
    }
}
