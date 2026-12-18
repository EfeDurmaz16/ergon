import ErgonAdd
import ErgonScan
import Foundation

/// `ergon build`: runs the build line `ergon add` prints, so `call` and `verify` find the app.
func runBuild(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--print"], values: ["--project"])
    guard options.positional.isEmpty else { fail("ergon build takes no tool name\n\n" + usage, code: 64) }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root). Run ergon add first.") }
        let command: String
        if manifest.target.kind == .swiftpm {
            command = "swift build --package-path " + ReportRenderer.shellQuoted(workspace.root)
        } else if let build = workspace.xcodeBuild(manifest) {
            for note in build.notes { FileHandle.standardError.write(Data("note: \(note)\n".utf8)) }
            command = build.command
        } else {
            fail("ergon.json names no Xcode project to build. Build the app in Xcode, then pass --binary to call and verify.")
        }
        print(command)
        if options.flags.contains("--print") { exit(0) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        try process.run()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
}
