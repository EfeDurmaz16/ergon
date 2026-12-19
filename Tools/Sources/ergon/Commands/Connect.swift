import ErgonAdd
import ErgonConnect
import ErgonVerify
import Foundation

/// The path a client should start `ergon` by. A symlink (Homebrew's bin) is kept as given,
/// because the file behind it moves with every upgrade.
func ergonExecutablePath() -> String {
    let given = CommandLine.arguments[0]
    if given.contains("/") {
        return URL(filePath: given, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
    }
    for folder in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
        let candidate = String(folder) + "/" + given
        if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return Bundle.main.executablePath ?? given
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: (try? encoder.encode(value)) ?? Data("null".utf8), as: UTF8.self))
}

private struct ConnectReport: Encodable {
    var client: String
    var file: String
    var entry: ServerEntry
    var action: String
    var written: Bool
    var backup: String?
}

func runConnect(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--per-app", "--live-list", "--remove", "--dry-run", "--yes", "--json"], values: ["--project", "--binary", "--name"])
    let environment = ClientEnvironment.current()
    let json = options.flags.contains("--json")

    var clients: [Client] = []
    var manual: [ManualClient] = []
    for word in options.positional {
        if word == "all" {
            let installed = Client.allCases.filter(environment.isInstalled)
            guard !installed.isEmpty else { fail("None of Codex, Claude Desktop, Claude Code or Cursor was found on this Mac.") }
            clients += installed
        } else if let client = Client(rawValue: word) {
            clients.append(client)
        } else if let client = ManualClient(rawValue: word) {
            manual.append(client)
        } else {
            fail("Unknown client \"\(word)\". Use one of: \(Client.allCases.map(\.rawValue).joined(separator: ", ")), all. "
                + "For \(ManualClient.allCases.map(\.rawValue).joined(separator: ", ")) it prints the entry to paste.", code: 64)
        }
    }
    clients = clients.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }

    let entry: ServerEntry
    if let name = options.values["--name"] {
        // An entry by its name, for a project whose ergon.json is gone (`ergon remove --all`).
        guard options.flags.contains("--remove"), !options.flags.contains("--per-app"), options.values["--project"] == nil, options.values["--binary"] == nil else {
            fail("--name goes with --remove alone: it names the entry to take out.", code: 64)
        }
        entry = .app(name: name, binary: "/")
    } else if options.flags.contains("--per-app") {
        do {
            let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
            guard let manifest = try workspace.loadManifest() else {
                fail("--per-app needs this project's ergon.json, and \(workspace.root) has none. Start with `ergon add`.")
            }
            entry = .app(name: clientConfigName(manifest.app), binary: appBinary(options, workspace, manifest))
        } catch let error as AddError {
            fail(error.description)
        } catch {
            fail("connect failed: \(error)", code: 70)
        }
    } else {
        guard options.values["--project"] == nil, options.values["--binary"] == nil else {
            fail("--project and --binary go with --per-app. Without it, connect adds the one catalog entry.", code: 64)
        }
        entry = .catalog(ergon: ergonExecutablePath())
    }

    // A client whose file ergon does not write: the entry to paste, and where. Nothing is changed.
    for client in manual where !json {
        print(client.answer(entry, removing: options.flags.contains("--remove")))
    }
    if !manual.isEmpty, clients.isEmpty { return }

    // With no client named: show where each one stands and change nothing.
    guard !clients.isEmpty else {
        for client in Client.allCases {
            let file = environment.configFile(for: client).path(percentEncoded: false)
            let state: String
            if !environment.isInstalled(client) {
                state = "not found"
            } else {
                do {
                    let plan = try Connector.plan(client, entry: entry, environment: environment)
                    state = plan.action == .unchanged ? "connected (\(entry.name))" : "not connected: ergon connect \(client.rawValue)"
                } catch let error as ConnectError {
                    state = "cannot be edited: \(error.description)"
                } catch { state = "\(error)" }
            }
            print("\(client.rawValue)\t\(state)\n\t\(file)")
        }
        return
    }

    if !json, !options.flags.contains("--remove"), !options.flags.contains("--per-app"), entry.command.contains("/.build/") {
        FileHandle.standardError.write(Data(
            "warning: this ergon runs from a build folder (\(entry.command)). The entry breaks when that folder is cleaned. Install it with ./scripts/install.sh, then run connect again.\n".utf8))
    }

    let removing = options.flags.contains("--remove")
    if removing, options.flags.contains("--live-list") { fail("--remove takes an entry out; --live-list goes with adding one.", code: 64) }
    var plans: [ConnectPlan] = []
    for client in clients {
        do {
            plans.append(removing ? try Connector.planRemoval(client, entry: entry, environment: environment)
                : try Connector.plan(client, entry: entry, environment: environment, codexLiveList: options.flags.contains("--live-list")))
        } catch let error as ConnectError {
            fail(error.description)
        } catch { fail("connect failed: \(error)", code: 70) }
    }

    let pending = plans.filter { $0.action != .unchanged }
    if !json {
        for plan in plans {
            let file = plan.file.path(percentEncoded: false)
            switch plan.action {
            case .unchanged where removing: print("\(plan.client.displayName): no \"\(plan.entry.name)\" entry in \(file). Nothing to remove.")
            case .remove where plan.deletesFile:
                print("\(plan.client.displayName): \(file) holds only the \"\(plan.entry.name)\" entry that ergon connect wrote. It did not exist before, so it is deleted.")
            case .remove:
                print("\(plan.client.displayName): removing \"\(plan.entry.name)\" from \(file)."
                    + (plan.restoresOriginal ? " The file goes back to what it was before ergon connect." : " The entry was changed since ergon connect wrote it, so only the entry is cut."))
            case .unchanged: print("\(plan.client.displayName): already connected as \"\(entry.name)\". No change to \(file).")
            case .create: print("\(plan.client.displayName): \(file) does not exist yet and will be created.")
            case .add: print("\(plan.client.displayName): adding \"\(entry.name)\" to \(file).")
            case .update: print("\(plan.client.displayName): \"\(entry.name)\" in \(file) differs and will be updated.")
            }
            print(plan.diff, terminator: "")
        }
    }

    var write = !pending.isEmpty && !options.flags.contains("--dry-run")
    if write, !options.flags.contains("--yes") {
        if isatty(STDIN_FILENO) != 0, !json {
            print("Write \(pending.count) file(s)? Each is copied to <name>.ergon-backup-<time> first. [y/N] ", terminator: "")
            fflush(stdout)
            let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            write = answer == "y" || answer == "yes"
            if !write { print("Nothing was written.") }
        } else {
            fail("Nothing was written: there is no terminal to ask in. Review the diff above, then pass --yes.")
        }
    }

    var reports: [ConnectReport] = []
    for plan in plans {
        var backup: URL?
        let writes = write && plan.action != .unchanged
        if writes {
            do { backup = try Connector.apply(plan).backup } catch let error as ConnectError {
                fail(error.description)
            } catch { fail("connect failed: \(error)", code: 70) }
            if !json {
                print("\(plan.deletesFile ? "Deleted" : "Wrote") \(plan.file.path(percentEncoded: false)).")
                if let backup { print("  Backup: \(backup.path(percentEncoded: false))") }
                print("  \(plan.client.reloadHint)")
            }
        }
        reports.append(ConnectReport(client: plan.client.rawValue, file: plan.file.path(percentEncoded: false), entry: plan.entry,
                                     action: plan.action.rawValue, written: writes, backup: backup?.path(percentEncoded: false)))
    }
    if json {
        printJSON(reports)
    } else if options.flags.contains("--dry-run"), !pending.isEmpty {
        print("Dry run: \(pending.count) file(s) would change. Nothing was written.")
    } else if write, removing {
        print("")
        print("Only the client entry is gone. The catalog and the app are untouched; `ergon remove --all` takes Ergon out of a project.")
    } else if write, entry.isCatalog {
        print("")
        print("The catalog serves only apps you allowed. See them with `ergon catalog list`, allow one with `ergon catalog allow <app-id>`.")
    }
}
