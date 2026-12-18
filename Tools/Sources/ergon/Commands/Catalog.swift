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
            let statuses = CatalogPolicy.status(entries: apps, list: try store.allowList())
            let open = RunningApps.openExecutables()
            if rest == ["--json"] {
                print(try catalogListJSON(store: store, statuses: statuses, open: open, problems: problems))
                break
            }
            for problem in problems { FileHandle.standardError.write(Data("warning: \(problem)\n".utf8)) }
            print("Catalog: \(store.directory.path(percentEncoded: false))")
            if apps.isEmpty { print("No apps registered. Launch an app built with Ergon, or run `ergon catalog register <binary>`.") }
            for status in statuses {
                let state =
                    switch status.state {
                    case .allowed: "allowed"
                    case .notAllowed: "not allowed (ergon catalog allow \(status.entry.id))"
                    case .commandChanged: "re-registered with another command, not allowed until you allow it again"
                    }
                let running = open.contains(RunningApps.resolved(status.entry.command[0])) ? ", open" : ""
                print("\(status.entry.id)\t\(status.entry.name)\t\(state)\(running)")
                print("\t\(status.entry.command.joined(separator: " "))")
                if !status.launchFor.isEmpty {
                    print("\topens for writes: " + status.launchFor.map { $0 == "*" ? "any client" : $0 }.joined(separator: ", "))
                }
                for tool in status.tools {
                    let who = tool.allowedFor.isEmpty ? "-" : "allowed for " + tool.allowedFor.map { $0 == "*" ? "any client" : $0 }.joined(separator: ", ")
                    print("\t\(tool.name)\t\(tool.effect.rawValue)\t\(who)")
                }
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
            if let entry = try store.registerPrinted(data) {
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

