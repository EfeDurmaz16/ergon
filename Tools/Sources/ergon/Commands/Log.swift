import ErgonAdd
import ErgonLog
import Foundation

/// `ergon log [app]`: what AI clients did through an app, read from its receipt log.
///
/// The app is the one named, else the one in this project's ergon.json, else the only app on
/// this Mac that has a log. Exits 1 when a log's hash chain does not verify, after printing
/// what could still be read.
func runLog(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json"], values: ["--dir", "--project", "--limit"])
    guard options.positional.count <= 1 else { fail("ergon log takes at most one app name\n\n" + usage, code: 64) }
    var limit: Int?
    if let text = options.values["--limit"] {
        guard let number = Int(text), number > 0 else { fail("--limit needs a whole number above 0.", code: 64) }
        limit = number
    }
    var app = options.positional.first
    if app == nil, options.values["--dir"] == nil {
        // In a project folder, the log is this project's app.
        let root = options.values["--project"] ?? FileManager.default.currentDirectoryPath
        app = (try? Workspace(root: root).loadManifest())??.app
    }
    do {
        let output = try LogCommand.run(
            app: app, directory: options.values["--dir"], limit: limit, json: options.flags.contains("--json"))
        print(output.text)
        exit(output.verified ? 0 : 1)
    } catch let error as LogError {
        fail(error.description)
    } catch {
        fail("log failed: \(error)", code: 70)
    }
}
