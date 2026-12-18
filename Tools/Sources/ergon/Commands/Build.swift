import ErgonAdd
import ErgonScan
import Foundation

/// `ergon build`: runs the build line `ergon add` prints, so `call` and `verify` find the app.
func runBuild(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--print", "--clean"], values: ["--project"])
    guard options.positional.isEmpty else { fail("ergon build takes no tool name\n\n" + usageForThisCommand(), code: 64) }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        if options.flags.contains("--clean") {
            let folder = workspace.xcodeBuildFolder
            print(try workspace.removeXcodeBuildCache() ? "Removed \(folder)" : "No build cache at \(folder)")
            exit(0)
        }
        guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root). Run ergon add first.") }
        exit(buildApp(workspace, manifest, printOnly: options.flags.contains("--print")))
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
}

/// Builds the app the way ergon.json says and returns the build's exit status. Used by
/// `ergon build` and by `ergon init`.
func buildApp(_ workspace: Workspace, _ manifest: ErgonManifest, printOnly: Bool = false) -> Int32 {
    let command: String
    if manifest.target.kind == .swiftpm {
        command = "swift build --package-path " + ReportRenderer.shellQuoted(workspace.root)
    } else if workspace.xcodeBuild(manifest) != nil {
        // Resolve packages first, so a binary framework (Sparkle) can change the line.
        if let resolve = workspace.xcodeResolveCommand(manifest), !printOnly {
            print(resolve)
            let status = shell(resolve)
            guard status == 0 else { return status }
        }
        guard let build = workspace.xcodeBuild(manifest) else { fail("ergon.json names no Xcode target.") }
        for note in build.notes { FileHandle.standardError.write(Data("note: \(note)\n".utf8)) }
        command = build.command
    } else {
        fail("ergon.json names no Xcode project to build. Build the app in Xcode, then pass --binary to call and verify.")
    }
    print(command)
    fflush(stdout)
    if printOnly { return 0 }
    let status = shell(command)
    if manifest.target.kind != .swiftpm {
        let size = workspace.xcodeBuildCacheSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "empty"
        FileHandle.standardError.write(Data("Build cache: \(workspace.xcodeBuildFolder) (\(size)). `ergon build --clean` removes it.\n".utf8))
    }
    return status
}

/// Runs `command` with /bin/sh, output to this terminal, and returns its exit status.
private func shell(_ command: String) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    do { try process.run() } catch { fail("Cannot run /bin/sh: \(error)") }
    process.waitUntilExit()
    return process.terminationStatus
}
