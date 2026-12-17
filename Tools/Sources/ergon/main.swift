import ErgonScan
import Foundation

let usage = """
usage: ergon scan [path] [--json] [--include-tests]

  scan    Read Swift sources under path (default: current folder) and list functions,
          methods, computed properties, and App Intents that could become MCP tools.
          Files are only read: nothing is compiled, run, or uploaded. Symlinks are not followed.

  --json           Print the versioned JSON report (schemaVersion \(ScanReport.currentSchemaVersion)) for `ergon add`.
  --include-tests  Also scan test files and folders.
  --version        Print the version.
"""

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") { print(usage); exit(0) }
if arguments.contains("--version") { print("ergon \(ErgonScanner.version)"); exit(0) }
guard arguments.first == "scan" else { fail(usage, code: 64) }
arguments.removeFirst()

var json = false
var options = ScanOptions()
var path: String?
for argument in arguments {
    switch argument {
    case "--json": json = true
    case "--include-tests": options.includeTests = true
    default:
        if argument.hasPrefix("-") { fail("unknown option \(argument)\n\n" + usage, code: 64) }
        if path != nil { fail("only one path is accepted\n\n" + usage, code: 64) }
        path = argument
    }
}

let started = Date()
do {
    let report = try ErgonScanner.scan(root: path ?? FileManager.default.currentDirectoryPath, options: options)
    if json {
        print(try ReportRenderer.json(report))
    } else {
        print(ReportRenderer.table(report))
        print(String(format: "Scan took %.2f s.", Date().timeIntervalSince(started)))
    }
} catch let error as ScanError {
    fail(error.description, code: 66)
} catch {
    fail("scan failed: \(error)", code: 70)
}
