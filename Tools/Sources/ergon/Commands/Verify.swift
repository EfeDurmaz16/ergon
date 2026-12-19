import ErgonAdd
import ErgonCatalog
import ErgonConnect
import ErgonScan
import ErgonVerify
import Foundation

func runVerify(_ arguments: [String]) async {
    let options = parse(arguments, flags: ["--direct", "--json", "--writes", "--live", "--yes", "--catalog", "--selection", "--real", "--send"],
                        values: ["--project", "--tool", "--arguments", "--expected", "--expected-error", "--binary", "--repeat", "--with"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()

        if options.flags.contains("--selection") { runVerifySelection(options, workspace, manifest) }
        if options.flags.contains("--writes") {
            await runVerifyWrites(options, workspace, manifest)
        }
        // --live without --writes: the reads, answered by the running app instead of by a
        // second process with an empty home. It calls reads only and approves nothing.
        let live = options.flags.contains("--live")
        if live, options.flags.contains("--catalog") {
            fail("--live checks this project's app through its own `mcp` entry; --catalog starts the app itself. Use one of them.", code: 64)
        }

        var cases: [VerifyCase] = []
        if let tool = options.values["--tool"] {
            let expectedError = options.values["--expected-error"]
            if expectedError != nil, options.values["--expected"] != nil {
                fail("Pass --expected for a value or --expected-error for a tool error, not both.", code: 64)
            }
            guard let expected = options.values["--expected"] ?? expectedError.map({ _ in "null" }) else {
                fail("--tool needs --expected '<json>', or --expected-error '<code or words>' when the right answer is a tool error.", code: 64)
            }
            if live, manifest?.actions.first(where: { $0.name == tool })?.effect == .write {
                fail("\(tool) is a write. --live calls reads only; a write is checked with `ergon verify --writes --live`, where you approve it in the app.")
            }
            cases = [VerifyCase(tool: tool, arguments: try parseJSON(options.values["--arguments"] ?? "{}", "--arguments"),
                                expected: try parseJSON(expected, "--expected"), expectedError: expectedError)]
        } else {
            guard let manifest else { fail("No ergon.json in \(workspace.root). Pass --tool, --arguments, and --expected.") }
            let plan = VerifyPlan(manifest)
            for note in plan.notes { print(note) }
            if let report = try? workspace.scan(manifest) {
                for finding in EffectGate.findings(manifest, report: report) {
                    FileHandle.standardError.write(Data(("warning: " + finding.summary + "\n").utf8))
                }
            }
            cases = plan.cases
            guard !cases.isEmpty else { fail("Nothing to verify: no read has an example.") }
        }

        let command: [String]
        var hooks: (lines: [String], missingCheck: Bool) = ([], false)
        var serverEnvironment: [String: String] = [:]
        if options.flags.contains("--catalog") {
            // The same server a client's single `ergon` entry starts, with the user's own catalog
            // folder. Everything else stays isolated, and the app it starts inherits that.
            let store = try catalogForVerify()
            let checked = try catalogCases(cases, explicit: options.values["--tool"] != nil, manifest: manifest, store: store,
                                           direct: options.flags.contains("--direct"))
            cases = checked.cases
            // The catalog starts each app with plain `mcp`, which only logs a missing check hook.
            // Ask each app the way the other paths do, so this route cannot pass what they fail.
            for binary in checked.appBinaries {
                let found = builtHookWarnings(binary)
                hooks.lines += found.lines
                hooks.missingCheck = hooks.missingCheck || found.missingCheck
            }
            command = [ergonExecutablePath(), "catalog", "mcp"]
            serverEnvironment["ERGON_CATALOG_DIR"] = store.directory.path(percentEncoded: false)
        } else {
            let binary = appBinary(options, workspace, manifest)
            hooks = builtHookWarnings(binary)
            command = [binary, "mcp"]
        }
        for line in hooks.lines { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        // A live read runs inside the open app, on real data, with nobody asked. What ergon.json
        // and the scan say about it is the only guard, so without them nothing is called.
        func openEffects() -> [EffectGate.Finding]? {
            guard let manifest, let report = try? workspace.scan(manifest) else { return nil }
            return EffectGate.findings(manifest, report: report)
        }
        if live {
            LiveGate.require(cases.map(\.tool), workspace: workspace, manifest: manifest, binary: command[0], findings: openEffects(), again: "ergon verify --live")
        }
        let repeatCount = Int(options.values["--repeat"] ?? "0") ?? 0

        // A read marked "needsApp" in ergon.json answers only from the running app. Without
        // --live it is checked there when the app is open, and named as not checked when it is not.
        var liveCases: [VerifyCase] = []
        var notChecked: [VerifyCase] = []
        if !live, !options.flags.contains("--catalog"), options.values["--tool"] == nil, let app = manifest?.app {
            let split = LiveNeed.split(cases, needing: LiveNeed.tools(root: workspace.root),
                                       appIsOpen: LiveApp.isListening(app: app, binary: command[0]))
            (cases, liveCases, notChecked) = (split.closed, split.live, split.notChecked)
        }
        // The same guard for a read that goes to the open app without the flag.
        var refusedLive: [String] = []
        if !liveCases.isEmpty {
            refusedLive = LiveGate.refused(liveCases.map(\.tool), findings: openEffects())
            if let app = manifest?.app, let other = LiveApp.otherBuild(app: app, binary: command[0]) {
                refusedLive = liveCases.map { "refused\t\($0.tool)\tthe \(app) that is open is \(other), not this build" }
            }
            if !refusedLive.isEmpty { liveCases = [] }
        }

        VerifyTemp.removeOnInterrupt()
        var path: VerifyClient = options.flags.contains("--direct") ? .direct : .codex
        let quiet = options.flags.contains("--json")
        // Asked again right before each live call: the app may quit while Codex starts.
        func liveCheck(_ live: Bool) -> (@Sendable () -> Bool)? {
            guard live, let app = manifest?.app else { return nil }
            let binary = command[0]
            return { LiveApp.isListening(app: app, binary: binary) && LiveApp.otherBuild(app: app, binary: binary) == nil }
        }
        func run(_ cases: [VerifyCase], live: Bool) async throws -> [VerifyResult] {
            guard !cases.isEmpty else { return [] }
            guard path == .codex else {
                return try await verifyDirect(command: command, cases: cases, repeat: repeatCount, serverEnvironment: serverEnvironment,
                                              live: live, liveCheck: liveCheck(live))
            }
            do {
                // Starting Codex is the slow part, and it says nothing while it does.
                if !quiet { FileHandle.standardError.write(Data("Starting Codex and the app's server...\n".utf8)) }
                var progress: (@Sendable (String) -> Void)?
                if !quiet { progress = { line in FileHandle.standardError.write(Data((line + "\n").utf8)) } }
                return try await verifyWithCodex(command: command, cases: cases, repeat: repeatCount, serverEnvironment: serverEnvironment,
                                                 live: live, liveCheck: liveCheck(live), progress: progress)
            } catch let failure as VerifyFailure where failure.kind == .codexMissing {
                FileHandle.standardError.write(Data("Codex was not found, so this run speaks MCP directly. \(failure.message)\n".utf8))
                path = .direct
                return try await verifyDirect(command: command, cases: cases, repeat: repeatCount, serverEnvironment: serverEnvironment,
                                              live: live, liveCheck: liveCheck(live))
            }
        }
        var results = try await run(cases, live: live)
        results += try await run(liveCases, live: true)
        let answering = (live || !liveCases.isEmpty) ? manifest.flatMap { LiveApp.owner(app: $0.app, binary: command[0]) } : nil
        let skipped = refusedLive + notChecked.map { LiveNeed.notCheckedLine($0.tool, open: LiveApp.openCommand(binary: command[0])) }
        if quiet { for line in skipped { FileHandle.standardError.write(Data((line + "\n").utf8)) } }

        if options.flags.contains("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(results), as: UTF8.self))
        } else {
            let codexVersion = results.first?.codexVersion.map { " (\($0))" } ?? ""
            print("Path: \(path == .codex ? "Codex app-server" + codexVersion : "direct MCP over stdio, not a Codex verification")")
            print("Server: \(command.joined(separator: " "))")
            if live {
                print("Live: the answers come from the running \(manifest?.app ?? "app"), with its real data, and are printed here as `actual`. Only reads are called; no write is run or approved.")
                print("The app records each call in its own receipts, as it does for any client.")
            } else if !liveCases.isEmpty {
                print("Live: \(liveCases.map(\.tool).joined(separator: ", ")) answered from the running \(manifest?.app ?? "app"), which ergon.json says it needs. Only reads are called; no write is run or approved.")
            }
            if let startup = results.first?.startupMs {
                let discovery = results.first?.discoveryMs.map { ", tool list \(Int($0)) ms" } ?? ""
                print("Startup: \(String(format: "%.1f", startup / 1000)) s\(discovery)")
            }
            for result in results {
                let mark = result.verified ? "verified" : "FAILED"
                let actual = result.actual.map { (try? String(decoding: $0.encoded(), as: UTF8.self)) ?? "?" } ?? "-"
                let expected = (try? String(decoding: result.expected.encoded(), as: UTF8.self)) ?? "?"
                let arguments = (try? String(decoding: result.arguments.encoded(), as: UTF8.self)) ?? "?"
                let wanted = cases.first { $0.tool == result.tool && $0.arguments == result.arguments }?.expectedError
                    .map { "expected error \"\($0)\"" } ?? "expected \(expected)"
                print("\(mark)\t\(result.tool) \(arguments)\t\(wanted)\tactual \(actual)\t[\(result.client.rawValue)]")
                if let failure = result.failure { print("\t\(printable(failure.description, keeping: ["\n", "\t"]))") }
                if result.failure?.kind == .appNotRunning {
                    let open = LiveApp.openCommand(binary: command[0])
                    print(live ? "\tOpen the app (\(open)), then run `ergon verify --live` again."
                        : "\tThis tool needs the running app. Open it (\(open)), then run `ergon verify --live`.")
                }
                for warning in result.warnings { print("\twarning: \(warning)") }
            }
            for line in skipped { print(line) }
            let passed = results.filter(\.verified).count
            if live || !liveCases.isEmpty { print("Answered by: \(answering ?? LiveApp.unknownOwner)") }
            print("\(passed)/\(results.count) verified."
                + (notChecked.isEmpty ? "" : " \(notChecked.count) not checked: the app is closed.")
                + (refusedLive.isEmpty ? "" : " \(refusedLive.count) refused."))
        }
        if hooks.missingCheck {
            FileHandle.standardError.write(Data("A check ergon.json asks for is not in the app, so its bound is not enforced. See the warning above.\n".utf8))
        }
        // A read that needs the closed app is named above and does not fail the run: nothing about it is known to be wrong.
        exit(results.allSatisfy(\.verified) && !(results.isEmpty && skipped.isEmpty) && !hooks.missingCheck && refusedLive.isEmpty ? 0 : 1)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch let error as AddError {
        fail(error.description)
    } catch let error as CatalogError {
        fail(error.description)
    } catch {
        fail("verify failed: \(error)", code: 70)
    }
}

private func catalogForVerify() throws -> CatalogStore { try CatalogStore.standard() }

/// The cases as the catalog names them, `<app>__<tool>`, after checking that the catalog would
/// serve them at all. Each refusal names the one command that fixes it.
/// The id an app registers under: the catalog's rule (lowercase letters, digits and single
/// hyphens, at most 32 characters, a letter first), which is stricter than a client config name.
func catalogAppID(_ app: String) -> String {
    var id = String(ClientKey.fold(clientConfigName(app)).prefix(32))
    while id.hasSuffix("-") { id.removeLast() }
    if let first = id.unicodeScalars.first, !(first >= "a" && first <= "z") { id = "app-" + id }
    return id.isEmpty ? "app" : id
}

private func catalogCases(_ cases: [VerifyCase], explicit: Bool, manifest: ErgonManifest?, store: CatalogStore, direct: Bool) throws
    -> (cases: [VerifyCase], appBinaries: [String])
{
    var cases = cases
    if !explicit, let manifest {
        let id = catalogAppID(manifest.app)
        cases = cases.map { VerifyCase(tool: id + CatalogName.separator + $0.tool, arguments: $0.arguments, expected: $0.expected) }
    }
    let (entries, _) = store.entries()
    let statuses = CatalogPolicy.status(entries: entries, list: try store.allowList())
    let folder = (store.directory.path(percentEncoded: false) as NSString).standardizingPath
    var appBinaries: [String] = []
    for item in cases {
        // Only the first separator divides app from tool: a tool may be named read__value.
        guard let name = CatalogName.parse(item.tool) else {
            throw CatalogError("With --catalog, --tool is the catalog's name for it: <app>__<tool>, such as timesheet__invoiceTotal. `ergon catalog list` shows the names.")
        }
        let parts = [name.app, name.tool]
        guard let status = statuses.first(where: { $0.entry.id == parts[0] }) else {
            throw CatalogError("No app \"\(parts[0])\" is registered in the catalog at \(folder). Register it: ergon catalog register <built app binary>")
        }
        guard status.state == .allowed else {
            throw CatalogError("\(parts[0]) is registered but \(status.state == .commandChanged ? "it registered again from another path, so its grant no longer applies. Accept this copy: ergon catalog accept \(parts[0])" : "not allowed. Allow it: ergon catalog allow \(parts[0])")")
        }
        guard let tool = status.tools.first(where: { $0.name == parts[1] }) else {
            throw CatalogError("\(parts[0]) does not register a tool \(parts[1]). It registers: \(status.tools.map(\.name).joined(separator: ", ")). If the app changed, register it again.")
        }
        // A grant for one client reaches only that client. Through Codex this run is Codex
        // (it names itself codex-mcp-client); with --direct it is neither Codex nor Claude.
        let served = tool.allowedFor.contains { key in
            key == AppStatus.anyClient || (!direct && ClientKey.matches(key: key, clientName: "codex-mcp-client"))
        }
        guard served else {
            let only = tool.allowedFor.isEmpty ? "no grant covers it" : "it is allowed for \(tool.allowedFor.joined(separator: ", ")) only"
            let how = direct ? "this run speaks to the catalog directly" : "this run goes through Codex"
            throw CatalogError("\(item.tool) is not served here: \(only), and \(how). Allow it: ergon catalog allow \(parts[0])\(tool.effect == .write ? " --writes" : "")")
        }
        // An app built with Ergon is registered as `<binary> mcp`.
        let command = status.entry.command
        if command.count >= 2, command[1] == "mcp", !appBinaries.contains(command[0]) { appBinaries.append(command[0]) }
    }
    return (cases, appBinaries)
}

/// `ergon verify --writes`: what each write promises, checked without running any of them.
/// With `--live`, each write with an example is walked through Deny, Approve and a repeat in the
/// running app, with the developer at the prompt. Nothing here approves a write.
private func runVerifyWrites(_ options: Options, _ workspace: Workspace, _ manifest: ErgonManifest?) async -> Never {
    guard let manifest else { fail("No ergon.json in \(workspace.root). --writes checks the writes it lists.") }
    let plan = VerifyPlan(manifest)
    guard !plan.writes.isEmpty else { fail("Nothing to verify: ergon.json selects no write.") }
    let binary = appBinary(options, workspace, manifest)
    let command = [binary, "mcp"]
    let live = options.flags.contains("--live")
    let json = options.flags.contains("--json")
    @Sendable func say(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
    do {
        let results: [WriteCheckResult]
        if live {
            let walked = plan.writes.filter { $0.expected != nil }.map(\.tool)
            say("This runs each of these writes once in the open \(manifest.app), on its real data: "
                + (walked.isEmpty ? "none (no write has an example)" : walked.joined(separator: ", ")) + ".")
            say("You press Deny, then Approve, when \(manifest.app) asks. Nothing is approved for you.")
            if !options.flags.contains("--yes") {
                say("Type yes to continue:")
                guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { fail("Stopped. Nothing was called.") }
            }
            results = try await verifyWritesLive(command: command, writes: plan.writes, app: manifest.app) { say($0) }
        } else {
            results = try await verifyWritesClosed(command: command, writes: plan.writes, reads: plan.reads)
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(results), as: UTF8.self))
        } else {
            print("Path: " + (live ? "the running app, approved by you" : "direct MCP over stdio with the app closed; no write is run"))
            print("Server: \(command.joined(separator: " "))")
            for result in results {
                let mark = result.verified ? "verified" : result.failure == nil ? "skipped" : "FAILED"
                print("\(mark)\t\(result.tool)")
                for check in result.checks { print("\tok: \(check)") }
                if let failure = result.failure { print("\t\(failure.description)") }
                for warning in result.warnings { print("\twarning: \(warning)") }
            }
            print("\(results.filter(\.verified).count)/\(results.count) writes verified.")
            if !live {
                print("This proves the listing and the refusal. To see Deny, Approve and the duplicate rule in the open app, run `ergon verify --writes --live`.")
            }
        }
        exit(results.contains { $0.failure != nil } || !results.contains(where: \.verified) ? 1 : 0)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch {
        fail("verify failed: \(error)", code: 70)
    }
}

/// The running app, as its own `mcp` entry would find it.
enum LiveApp {
    /// How to open the app whose executable is `binary`.
    static func openCommand(binary: String) -> String {
        guard let range = binary.range(of: ".app/Contents/MacOS/", options: .backwards) else { return "run \(ReportRenderer.shellQuoted(binary))" }
        return "open " + ReportRenderer.shellQuoted(String(binary[..<range.lowerBound]) + ".app")
    }

    /// Where the app listens: `<temporary folder>/ergon-<uid>/<name>.sock`, the rule in
    /// ErgonMCP's LiveSocket. A sandboxed app's temporary folder is in its container.
    static func socketPaths(app: String, binary: String, temporary: String = liveSocketBase(), home: String = NSHomeDirectory()) -> [String] {
        let safe = app.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        let file = "ergon-\(getuid())/" + (safe.isEmpty ? "app" : String(safe.prefix(40))) + ".sock"
        var bases = [temporary]
        if let range = binary.range(of: ".app/Contents/MacOS/", options: .backwards),
           let info = NSDictionary(contentsOfFile: String(binary[..<range.lowerBound]) + ".app/Contents/Info.plist"),
           let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty, !bundleID.contains("/") {
            bases.append(home + "/Library/Containers/\(bundleID)/Data/tmp")
        }
        return bases.map { ($0.hasSuffix("/") ? $0 : $0 + "/") + file }
    }

    /// True when something accepts a connection on one of the app's socket paths. A socket file
    /// with nobody behind it (the app quit without cleaning up) does not count.
    static func isListening(app: String, binary: String, temporary: String = liveSocketBase()) -> Bool {
        socketPaths(app: app, binary: binary, temporary: temporary).contains(where: accepts)
    }

    /// The catalog's probe: a stale socket file refuses, and a container path longer than a
    /// socket address is reached from inside its folder.
    static func accepts(_ path: String) -> Bool { AppLauncher.socketAccepts(path) }

    /// The executable of the process behind the app's socket, when the system says.
    static func owner(app: String, binary: String, temporary: String = liveSocketBase()) -> String? {
        socketPaths(app: app, binary: binary, temporary: temporary).lazy.compactMap(SocketOwner.executable).first
    }

    /// Said when the system does not report who is behind the socket (a sandboxed app's long
    /// container path): the build could not be confirmed.
    static let unknownOwner = "unknown process (the system did not say which executable is behind the socket, so it was not confirmed to be this build)"

    /// That executable when it is not `binary`: another copy of the app answers at this path.
    static func otherBuild(app: String, binary: String, temporary: String = liveSocketBase()) -> String? {
        guard let owner = owner(app: app, binary: binary, temporary: temporary) else { return nil }
        return isSameFile(owner, binary) ? nil : owner
    }

    static func isSameFile(_ a: String, _ b: String) -> Bool {
        func real(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return real(a) == real(b)
    }
}

/// What must not run in the open app.
enum LiveGate {
    /// Why these tools may not be called in the open app right now, or nil when they may.
    /// The order is the order a developer fixes them in.
    static func block(_ tools: [String], manifest: ErgonManifest?, needing: Set<String>, findings: [EffectGate.Finding]?,
                      isListening: (String) -> Bool, otherBuild: (String) -> String?, binary: String, again: String) -> String? {
        guard let manifest else {
            return "--live needs ergon.json: it says which tools are reads, and a live call runs in the open app on real data. "
                + "Run it in the project folder, or pass the project's path. Nothing was called."
        }
        for tool in tools {
            guard let action = manifest.actions.first(where: { $0.name == tool }) else {
                return "\(tool) is not in ergon.json, so it is not known to be a read. --live calls only reads ergon.json records. Nothing was called."
            }
            if action.effect == .write {
                return "\(tool) is a write. --live calls reads only; a write is checked with `ergon verify --writes --live`, where you approve it in the app."
            }
        }
        let refused = refused(tools, findings: findings)
        if !refused.isEmpty { return refused.joined(separator: "\n") + "\nNothing was called." }
        if !LiveNeed.hasLiveServer(manifest.actions.map { $0.effect == .write }, needing: needing) {
            // Only an app with a write, or a read that needs the app, serves from the running app.
            return "\(manifest.app) has no live server: every tool it has is a read that answers without the running app, "
                + "so it is checked and called without --live. --live is for an app with a write, or a read marked needsApp."
        }
        if !isListening(manifest.app) {
            // With the app closed its `mcp` entry may answer reads from a second process, and
            // that answer would pass for the app's.
            return "app_not_running: \(manifest.app) is not open, so there is no running app to read from. Nothing was called. "
                + "Open it (\(LiveApp.openCommand(binary: binary))), then run `\(again)` again."
        }
        if let other = otherBuild(manifest.app) {
            return "The \(manifest.app) that is open is \(other), not this build (\(binary)). Its answers would be reported as this build's. "
                + "Quit it and open this project's build. Nothing was called."
        }
        return nil
    }

    /// Stops the command unless the tools may be called in the open app.
    static func require(_ tools: [String], workspace: Workspace, manifest: ErgonManifest?, binary: String, findings: [EffectGate.Finding]?, again: String) {
        if let message = block(tools, manifest: manifest, needing: LiveNeed.tools(root: workspace.root), findings: findings,
                               isListening: { LiveApp.isListening(app: $0, binary: binary) },
                               otherBuild: { LiveApp.otherBuild(app: $0, binary: binary) }, binary: binary, again: again) {
            fail(message)
        }
    }

    static func findings(_ workspace: Workspace, _ manifest: ErgonManifest?) -> [EffectGate.Finding]? {
        guard let manifest, let report = try? workspace.scan(manifest) else { return nil }
        return EffectGate.findings(manifest, report: report)
    }

    /// One line for each tool that is refused: a read whose function now shows a sign of
    /// changing something that nobody accepted. `findings` nil means the scan could not run,
    /// and then nothing is known to be safe, so every tool is refused.
    static func refused(_ tools: [String], findings: [EffectGate.Finding]?) -> [String] {
        guard let findings else {
            return tools.map { "refused\t\($0)\tthe project could not be scanned, so it is not known to be a plain read; it is not run in the open app" }
        }
        return tools.compactMap { tool in
            findings.first { $0.tool == tool }.map { "refused\t\(tool)\tnot run in the open app: \($0.summary)" }
        }
    }
}

/// Reads that answer only from the running app: `"needsApp": true` or a receiver on the action in ergon.json.
enum LiveNeed {
    /// The tool names so marked. Read from the file itself, so it works before and after the
    /// manifest type knows the field.
    static func tools(root: String) -> Set<String> {
        guard let data = FileManager.default.contents(atPath: root + "/ergon.json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actions = object["actions"] as? [[String: Any]] else { return [] }
        // The same rule as ErgonManifest.Action.needsRunningApp: marked so, or bound to a receiver
        // (a window, a document), which only the running app has.
        return Set(actions.compactMap { action in
            let receiver = action["receiver"].map { !($0 is NSNull) } ?? false
            return action["needsApp"] as? Bool == true || receiver ? action["name"] as? String : nil
        })
    }

    /// `closed` run in a second process with an empty home; `live` run against the open app;
    /// `notChecked` need the app, and it is closed.
    static func split(_ cases: [VerifyCase], needing: Set<String>, appIsOpen: Bool)
        -> (closed: [VerifyCase], live: [VerifyCase], notChecked: [VerifyCase]) {
        let needs = cases.filter { needing.contains($0.tool) }
        return (cases.filter { !needing.contains($0.tool) }, appIsOpen ? needs : [], appIsOpen ? [] : needs)
    }

    /// What `ergon init` says at its end about reads it could not check, or nil.
    static func initNote(_ tools: [String], app: String, open: String) -> String? {
        guard !tools.isEmpty else { return nil }
        let subject = tools.count == 1 ? "1 tool was not checked" : "\(tools.count) tools were not checked"
        return "\(subject) (\(tools.joined(separator: ", "))): \(tools.count == 1 ? "it answers" : "they answer") only from the running \(app), and it is closed. "
            + "Open it (\(open)), then run `ergon verify --live`."
    }

    /// The generated app serves from the running app only when it has a write or a read that needs it.
    static func hasLiveServer(_ isWrite: [Bool], needing: Set<String>) -> Bool {
        isWrite.contains(true) || !needing.isEmpty
    }

    static func notCheckedLine(_ tool: String, open: String) -> String {
        "not checked\t\(tool)\tapp_not_running: it answers only from the running app. Open it (\(open)), then run `ergon verify --live`."
    }
}
