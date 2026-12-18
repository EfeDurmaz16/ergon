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
