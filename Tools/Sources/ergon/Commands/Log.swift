import ErgonAdd
import ErgonLog
import Foundation

/// `ergon log [app]`: what AI clients did through an app, read from its receipt log.
///
/// The app is the one named, else the one in this project's ergon.json, else the only app on
/// this Mac that has a log. Exits 1 when a log's hash chain does not verify, after printing
/// what could still be read.
///
/// `ergon log [app] --export <file>` writes every receipt to one signed file, `ergon log verify
/// <file> [--key <fingerprint>]` checks such a file on any Mac, and `ergon log --export-key`
/// prints the fingerprint of this Mac's signing key.
/// The text after `--limit`.
func logLimitText(_ options: Options) -> String? {
    options.values["--limit"] ?? options.lists["--limit"]?.last
}

func runLog(_ arguments: [String]) {
    let options = parse(
        arguments, flags: ["--json", "--reads", "--writes", "--export-key"],
        values: ["--dir", "--project", "--limit", "--client", "--correlation", "--since", "--until", "--tool", "--result", "--export", "--key"])
    let environment = ProcessInfo.processInfo.environment
    let keyURL = LogExport.keyURL(environment: environment, home: FileManager.default.homeDirectoryForCurrentUser)
    // `ergon log verify <file>`: with a file after it, "verify" is the command, not an app name.
    if options.positional.count == 2, options.positional[0] == "verify" {
        do {
            let verdict = try LogExport.verify(file: URL(filePath: options.positional[1]), expectedKey: options.values["--key"])
            print(verdict.text)
            exit(verdict.ok ? 0 : 1)
        } catch let error as ExportError {
            fail(error.description)
        } catch {
            fail("verify failed: \(error)", code: 70)
        }
    }
    if options.flags.contains("--export-key") {
        do {
            print(try LogExport.fingerprint(keyURL: keyURL))
            exit(0)
        } catch {
            fail("\(error)")
        }
    }
    if options.values["--export"] != nil {
        // An export is the whole log. A part of a chain cannot be verified.
        let narrowing = ["--limit", "--client", "--correlation", "--since", "--until", "--tool", "--result"].filter { options.values[$0] != nil || options.lists[$0] != nil }
            + ["--reads", "--writes", "--json"].filter { options.flags.contains($0) }
        guard narrowing.isEmpty else {
            fail("--export writes the whole log, so it cannot be combined with \(narrowing.joined(separator: ", ")).", code: 64)
        }
    }
    guard options.values["--key"] == nil else { fail("--key goes with ergon log verify <file>.", code: 64) }
    // --tool and --result take one name or several with commas between them.
    func list(_ flag: String) -> [String] {
        (options.values[flag] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    guard options.positional.count <= 1 else { fail("ergon log takes at most one app name\n\n" + usage, code: 64) }
    var limit: Int?
    if let text = logLimitText(options) {
        guard let number = Int(text), number > 0 else { fail("--limit needs a whole number above 0.", code: 64) }
        limit = number
    }
    var filter = LogFilter(
        client: options.values["--client"], tools: Set(list("--tool")), correlation: options.values["--correlation"])
    for text in list("--result") {
        guard let result = LogFilter.result(text) else {
            fail("--result is one of: " + LogEntry.Result.allCases.map { $0.label.replacingOccurrences(of: " ", with: "-") }.joined(separator: ", ") + ".", code: 64)
        }
        filter.results.insert(result)
    }
    guard !(options.flags.contains("--reads") && options.flags.contains("--writes")) else { fail("Pass --reads or --writes, not both.", code: 64) }
    if options.flags.contains("--reads") { filter.kind = .read }
    if options.flags.contains("--writes") { filter.kind = .write }
    for (flag, path) in [("--since", \LogFilter.since), ("--until", \LogFilter.until)] {
        guard let text = options.values[flag] else { continue }
        guard let moment = LogFilter.moment(text) else {
            fail("\(flag) needs a time ago such as 30m, 2h or 7d, or a local date such as 2026-12-18 or '2026-12-18 09:30'.", code: 64)
        }
        filter[keyPath: path] = moment
    }
    var app = options.positional.first
    if app == nil, options.values["--dir"] == nil {
        // In a project folder, the log is this project's app.
        let root = options.values["--project"] ?? FileManager.default.currentDirectoryPath
        app = (try? Workspace(root: root).loadManifest())??.app
    }
    if let destination = options.values["--export"] {
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let folder = try LogCommand.resolve(app: app, directory: options.values["--dir"], environment: environment, home: home)
            // The app's name as the file states it: the one given, else the one whose folder was
            // found. A bare --dir names no app.
            let name = app ?? (options.values["--dir"] == nil ? folder.deletingLastPathComponent().lastPathComponent : "")
            let exported = try LogExport.export(directory: folder, app: name, to: URL(filePath: destination), keyURL: keyURL)
            print(exported.text)
            exit(exported.verified ? 0 : 1)
        } catch let error as LogError {
            fail(error.description)
        } catch let error as ExportError {
            fail(error.description)
        } catch {
            fail("export failed: \(error)", code: 70)
        }
    }
    do {
        let output = try LogCommand.run(
            app: app, directory: options.values["--dir"], limit: limit, json: options.flags.contains("--json"), filter: filter)
        print(output.text)
        exit(output.verified ? 0 : 1)
    } catch let error as LogError {
        fail(error.description)
    } catch {
        fail("log failed: \(error)", code: 70)
    }
}
