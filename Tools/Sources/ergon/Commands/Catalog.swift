import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

func runCatalog(_ arguments: [String]) async {
    guard let command = arguments.first else { fail(usage, code: 64) }
    let rest = Array(arguments.dropFirst())
    do {
        let store = try CatalogStore.standard()
        switch command {
        case "list":
            guard rest.isEmpty || rest == ["--json"] else { fail("ergon catalog list takes only --json.", code: 64) }
            let (apps, problems) = store.entries()
            let list = try store.allowList()
            let statuses = CatalogPolicy.status(entries: apps, list: list)
            let unregistered = CatalogPolicy.unregisteredGrants(entries: apps, list: list)
            let open = RunningApps.openExecutables()
            if rest == ["--json"] {
                print(try catalogListJSON(
                    store: store, statuses: statuses, open: open, problems: problems, unregisteredGrants: unregistered))
                break
            }
            for problem in problems { FileHandle.standardError.write(Data("warning: \(problem)\n".utf8)) }
            print(catalogListText(store: store, statuses: statuses, open: open, unregisteredGrants: unregistered), terminator: "")
        case "status", "doctor":
            guard rest.isEmpty || rest == ["--json"] else { fail("ergon catalog \(command) takes only --json.", code: 64) }
            let report = CatalogReport.make(store: store, open: RunningApps.openExecutables())
            let json = rest == ["--json"]
            if command == "status" {
                print(json ? report.statusJSON() : report.statusText(), terminator: json ? "\n" : "")
            } else {
                print(json ? report.doctorJSON() : report.doctorText(), terminator: json ? "\n" : "")
                if report.problems > 0 { exit(1) }
            }
        case "register" where rest.first == "--server":
            guard rest.count >= 3 else {
                fail("ergon catalog register --server <app-id> <server binary> [server arguments...]", code: 64)
            }
            let binary = URL(filePath: rest[2], relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
            let entry = try await store.registerServer(
                id: rest[1], command: [binary] + rest.dropFirst(3), environment: ProcessInfo.processInfo.environment)
            print("Registered \(entry.id) (\(entry.name)) in \(store.directory.path(percentEncoded: false))")
            for tool in entry.tools { print("\(tool.name)\t\(tool.effect.rawValue)") }
            print("Not allowed yet. Review the tools above, then run `ergon catalog allow \(entry.id)`.")
        case "register":
            guard let given = rest.first, !given.hasPrefix("--") else {
                fail("ergon catalog register needs the app's binary path.", code: 64)
            }
            let binary = URL(filePath: given, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
            guard FileManager.default.isExecutableFile(atPath: binary) else { fail("No executable at \(binary).") }
            var environment = ProcessInfo.processInfo.environment
            environment["ERGON_CATALOG_DIR"] = store.directory.path(percentEncoded: false)
            // The app prints its entry and this process writes it: a sandboxed app may not write here.
            environment["ERGON_CATALOG_PRINT"] = "1"
            let process = Process()
            process.executableURL = URL(filePath: binary)
            process.arguments = ["mcp"] + rest.dropFirst() + ["--register"]
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                print(String(decoding: data, as: UTF8.self), terminator: "")
                fail("\(binary) mcp --register failed (status \(process.terminationStatus)). Rebuild it with the current Ergon.")
            }
            if let entry = try store.registerPrinted(data, binary: binary) {
                print("Registered \(entry.id) in \(store.directory.path(percentEncoded: false))")
                for tool in entry.tools { print("\(tool.name)\t\(tool.effect.rawValue)") }
                print("Not allowed yet. Review the tools above, then run `ergon catalog allow \(entry.id)`.")
                return
            }
            let output = String(decoding: data, as: UTF8.self)
            print(output, terminator: "")
            // The app prints "Registered <id> in <directory>" first.
            // The id is the word after "Registered" or "Already registered".
            let id = output.split(separator: "\n").first(where: { $0.contains("egistered ") })?
                .split(separator: " ").drop(while: { !$0.hasSuffix("egistered") }).dropFirst().first.map(String.init) ?? "<app-id>"
            print("Not allowed yet. Review the tools above, then run `ergon catalog allow \(id)`.")
        case "allow":
            let options = parse(Array(rest.dropFirst()), flags: ["--writes", "--launch"], values: ["--only", "--client"])
            guard let id = rest.first, !id.hasPrefix("--"), options.positional.isEmpty else {
                fail("ergon catalog allow takes one app id.", code: 64)
            }
            let grant = try store.allow(
                id, writes: options.flags.contains("--writes"), only: Set(options.lists["--only"] ?? []),
                client: options.values["--client"], launch: options.flags.contains("--launch"))
            let who = options.values["--client"].map { "for \($0) only" } ?? "for any client"
            print("Allowed \(id) \(who): \(grant.command.joined(separator: " "))")
            for (name, effect) in grant.tools.sorted(by: { $0.key < $1.key }) {
                print("\t\(CatalogName.compose(app: id, tool: name) ?? name)\t\(effect.rawValue)")
            }
            if let launch = grant.launch {
                print("A write while the app is closed opens it (open \(launch.openArguments.joined(separator: " "))) and waits for it. The write still asks in the app.")
            } else if grant.tools.values.contains(.write) {
                print("Writes still ask in the app before they run.")
            }
        case "deny":
            let options = parse(Array(rest.dropFirst()), flags: [], values: ["--client"])
            guard let id = rest.first, !id.hasPrefix("--"), options.positional.isEmpty else {
                fail("ergon catalog deny takes one app id.", code: 64)
            }
            let client = options.values["--client"]
            print(try store.deny(id, client: client) ? "Denied \(id)\(client.map { " for \($0)" } ?? "")." : "\(id) was not allowed.")
        case "expose":
            let options = parse(Array(rest.dropFirst()), flags: [], values: ["--client"])
            guard let word = rest.first, options.positional.isEmpty, word == "lazy" || word == "eager" || word == "default" else {
                fail("ergon catalog expose lazy|eager|default [--client name]", code: 64)
            }
            let client = options.values["--client"]
            let mode = Exposure(rawValue: word)
            try store.setExposure(mode, client: client)
            let who = client.map { " for \($0)" } ?? " for every client"
            print(mode.map { "ergon catalog mcp now lists tools \($0 == .lazy ? "lazily" : "eagerly")\(who). A running session picks it up on its next tools/list." }
                ?? "Removed the exposure setting\(who).")
        case "accept":
            let options = parse(Array(rest.dropFirst()), flags: [], values: ["--client"])
            guard let id = rest.first, !id.hasPrefix("--"), options.positional.isEmpty else {
                fail("ergon catalog accept takes one app id.", code: 64)
            }
            let changed = try store.acceptCommand(id, client: options.values["--client"])
            print(changed == 0
                ? "Every grant for \(id) already names the command it registers now."
                : "Accepted the command \(id) registers now for \(changed) grant\(changed == 1 ? "" : "s"). What each grant allows is unchanged.")
        case "pause", "resume":
            let options = parse(Array(rest.dropFirst()), flags: [], values: ["--client"])
            guard let id = rest.first, !id.hasPrefix("--"), options.positional.isEmpty else {
                fail("ergon catalog \(command) takes one app id.", code: 64)
            }
            let client = options.values["--client"]
            let who = client.map { " for \($0)" } ?? " for any client"
            let changed = try store.setPaused(command == "pause", app: id, client: client)
            print(changed
                ? (command == "pause" ? "Paused \(id)\(who). Its grant is kept; resume it with `ergon catalog resume \(id)\(client.map { " --client \($0)" } ?? "")`." : "Resumed \(id)\(who).")
                : "\(id) was already \(command == "pause" ? "paused" : "active")\(who).")
        case "mcp":
            guard rest.count <= 1, rest.allSatisfy({ $0 == "--lazy" || $0 == "--eager" }) else {
                fail("ergon catalog mcp takes only --lazy or --eager.", code: 64)
            }
            let forced: Exposure? = rest.first.map { $0 == "--lazy" ? .lazy : .eager }
            await CatalogServer.serve(store: store, environment: ProcessInfo.processInfo.environment, exposure: forced)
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

