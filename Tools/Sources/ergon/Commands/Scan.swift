import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

func runScan(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--include-tests"], values: [])
    guard options.positional.count <= 1 else { fail("only one path is accepted\n\n" + usage, code: 64) }
    var scanOptions = ScanOptions()
    scanOptions.includeTests = options.flags.contains("--include-tests")
    let started = Date()
    do {
        let report = try ErgonScanner.scan(root: options.positional.first ?? FileManager.default.currentDirectoryPath, options: scanOptions)
        if options.flags.contains("--json") {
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
}

/// Print every diff, then write unless --dry-run.
