import ErgonAdd
import ErgonConnect
import ErgonVerify
import Foundation

private struct BundleReport: Encodable {
    var output: String
    var bytes: Int
    var manifest: JSON
    var written: Bool
}

func runBundle(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--catalog", "--dry-run", "--json"],
                        values: ["--app", "--embed", "--project", "--output", "--version", "--author", "--description"])
    guard options.positional.isEmpty else { fail("ergon bundle takes no positional arguments\n\n" + usage, code: 64) }
    let modes = [options.flags.contains("--catalog"), options.values["--app"] != nil, options.values["--embed"] != nil].filter { $0 }.count
    guard modes <= 1 else { fail("Pass one of --catalog, --app or --embed.", code: 64) }
    func absolute(_ path: String) -> String {
        URL(filePath: path, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
    }
    /// "2.8" is a common app version; the bundle format wants three parts.
    func semantic(_ version: String) -> String {
        version.range(of: #"^\d+\.\d+$"#, options: .regularExpression) != nil ? version + ".0" : version
    }

    do {
        let spec: BundleSpec
        if options.flags.contains("--catalog") {
            spec = BundleSpec(
                name: ServerEntry.catalogName, displayName: "Ergon", version: semantic(options.values["--version"] ?? "0.1.0"),
                description: options.values["--description"]
                    ?? "Every Mac app you allowed in the Ergon catalog, as one set of tools. Apps ask you before any write.",
                author: options.values["--author"] ?? "Ergon", tools: [], launch: .catalog(ergon: ergonExecutablePath()))
        } else {
            let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
            guard let manifest = try workspace.loadManifest() else {
                fail("No ergon.json in \(workspace.root). Run this in the app's project, pass --project, or use --catalog.")
            }
            var version = options.values["--version"]
            let launch: BundleSpec.Launch
            if let app = options.values["--app"] {
                let info = try AppBundleInfo(path: absolute(app))
                guard FileManager.default.isExecutableFile(atPath: info.binary) else { fail("No executable at \(info.binary). Build the app first.") }
                version = version ?? info.version
                launch = .app(path: info.path, executable: info.executable, bundleIdentifier: info.bundleIdentifier)
            } else {
                let binary: String
                if let embed = options.values["--embed"] {
                    binary = absolute(embed)
                } else if manifest.target.kind == .swiftpm {
                    binary = appBinary(options, workspace, manifest)
                } else {
                    fail("Pass --app <path to \(manifest.app).app>. The bundle starts the installed app; it does not copy it.", code: 64)
                }
                guard FileManager.default.isExecutableFile(atPath: binary) else { fail("No executable at \(binary).") }
                launch = .embedded(binary: URL(filePath: binary))
            }
            let writes = manifest.actions.contains { $0.effect == .write }
            spec = BundleSpec(
                name: clientConfigName(manifest.app), displayName: manifest.app, version: semantic(version ?? "0.1.0"),
                description: options.values["--description"]
                    ?? "\(manifest.app) actions for AI clients." + (writes ? " \(manifest.app) asks you before any write." : ""),
                author: options.values["--author"] ?? manifest.app,
                tools: manifest.actions.map { .init(name: $0.name, description: $0.description) }, launch: launch)
        }

        let output = absolute(options.values["--output"] ?? spec.name + ".mcpb")
        let archive = try spec.archive()
        let dryRun = options.flags.contains("--dry-run")
        if !dryRun {
            do { try archive.write(to: URL(filePath: output), options: .atomic) } catch {
                fail("Cannot write \(output): \(error.localizedDescription)")
            }
        }
        if options.flags.contains("--json") {
            printJSON(BundleReport(output: output, bytes: archive.count, manifest: try spec.manifest(), written: !dryRun))
            return
        }
        if dryRun {
            print("# manifest.json")
            printJSON(try spec.manifest())
            print("# \(BundleSpec.launcherPath)")
            print(spec.launcher(), terminator: "")
            print("Dry run: \(output) would be \(archive.count) bytes. Nothing was written.")
            return
        }
        print("Wrote \(output) (\(archive.count) bytes).")
        if case .embedded = spec.launch {
            print("It holds a copy of the executable as built now. Run `ergon bundle` again after you rebuild.")
        }
        if options.values["--author"] == nil, !options.flags.contains("--catalog") {
            print("Author is \"\(spec.author)\". Pass --author to show your name in the client.")
        }
        print("Install: double-click the file, or drag it into Claude Desktop > Settings > Extensions.")
    } catch let error as ConnectError {
        fail(error.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("bundle failed: \(error)", code: 70)
    }
}
