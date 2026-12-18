import ErgonAdd
import ErgonLog
import Foundation

/// `ergon log [app]`: what AI clients did through an app, read from its receipt log.
///
/// The app is the one named, else the one in this project's ergon.json, else the only app on
/// this Mac that has a log. Exits 1 when a log's hash chain does not verify, after printing
/// what could still be read.
func runLog(_ arguments: [String]) {
    let options = parse(
        arguments, flags: ["--json", "--reads", "--writes"],
        values: ["--dir", "--project", "--limit", "--client", "--correlation", "--since", "--until", "--tool", "--result"])
    // --tool and --result take one name or several with commas between them.
    func list(_ flag: String) -> [String] {
        (options.values[flag] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    guard options.positional.count <= 1 else { fail("ergon log takes at most one app name\n\n" + usage, code: 64) }
    var limit: Int?
    if let text = options.values["--limit"] {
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
