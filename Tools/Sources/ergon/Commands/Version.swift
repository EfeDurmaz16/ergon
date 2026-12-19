import ErgonAdd
import ErgonConnect
import ErgonScan
import Foundation

/// `ergon version [--check] [--project path]`: this CLI's version, and with --check whether it
/// matches the Ergon package the project's app builds with. Reads files only.
func runVersion(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--check", "--json"], values: ["--project"])
    guard options.positional.isEmpty else { fail("ergon version takes no arguments\n\n" + usageForThisCommand(), code: 64) }
    let cli = ErgonScanner.version
    guard options.flags.contains("--check") else {
        print("ergon \(cli)")
        return
    }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        guard let manifest = try workspace.loadManifest() else {
            fail("\(workspace.root) has no ergon.json, so there is no Ergon package to compare with. ergon \(cli)")
        }
        let sources = VersionCheck.packageSources(root: workspace.root, dependency: manifest.ergon)
        let package = sources.lazy.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.compactMap(VersionCheck.packageVersion(inSource:)).first
        let verdict = VersionCheck.compare(cli: cli, package: package)
        let fix = VersionCheck.fix(verdict, cli: cli, dependency: manifest.ergon, swiftpm: manifest.target.kind == .swiftpm)
        if options.flags.contains("--json") {
            printJSON(["cli": cli, "package": package ?? "", "source": manifest.ergon.summary, "verdict": "\(verdict)", "fix": fix ?? ""])
        } else {
            print("ergon (this CLI)        \(cli)")
            print("Ergon package in \(manifest.app)   \(package ?? "not fetched yet")   (\(manifest.ergon.summary))")
            switch verdict {
            case .match: print("They match.")
            case .unknown: print("The package has not been fetched into this project yet. Build once, then run this again: \(fix ?? "")")
            case .packageOlder: print("The app builds with an older Ergon package than this CLI writes code for. \(fix ?? "")")
            case .cliOlder: print("This CLI is older than the Ergon package the app builds with. \(fix ?? "")")
            }
        }
        exit(verdict == .match ? 0 : 1)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("version failed: \(error)", code: 70)
    }
}
