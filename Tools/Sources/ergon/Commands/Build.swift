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
/// With `summary`, the build's own output goes to a log file under the project's .build folder:
/// an Xcode build prints thousands of lines, and the ones that matter are the errors.
func buildApp(_ workspace: Workspace, _ manifest: ErgonManifest, printOnly: Bool = false, summary: Bool = false) -> Int32 {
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
    guard !printOnly else { return 0 }
    guard summary else {
        let status = shell(command)
        reportBuildCache(workspace, manifest)
        return status
    }
    let log = workspace.root + "/.build/ergon-build.log"
    try? FileManager.default.createDirectory(atPath: workspace.root + "/.build", withIntermediateDirectories: true)
    print("Building. The full log is in \(log)")
    fflush(stdout)
    let started = Date()
    let status = shell("( \(command) ) > \(ReportRenderer.shellQuoted(log)) 2>&1")
    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    for line in BuildSummary.lines(log: text, status: status, seconds: Int(Date().timeIntervalSince(started))) { print(line) }
    reportBuildCache(workspace, manifest)
    return status
}

/// Says where an Xcode build put its files and how much room they take.
private func reportBuildCache(_ workspace: Workspace, _ manifest: ErgonManifest) {
    guard manifest.target.kind != .swiftpm else { return }
    let size = workspace.xcodeBuildCacheSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "empty"
    FileHandle.standardError.write(Data("Build cache: \(workspace.xcodeBuildFolder) (\(size)). `ergon build --clean` removes it.\n".utf8))
}

/// What to show of a build log: one line when it worked, the errors when it did not.
enum BuildSummary {
    static let shown = 15

    static func lines(log: String, status: Int32, seconds: Int) -> [String] {
        let all = log.split(whereSeparator: \.isNewline).map(String.init)
        let warnings = all.filter { $0.contains(": warning:") }.count
        guard status != 0 else {
            return ["Built in \(seconds) s" + (warnings > 0 ? ", \(warnings) warning line(s) in the log." : ".")]
        }
        // The same error is printed once per architecture and again in the closing summary.
        var seen = Set<String>()
        let errors = all.filter { $0.contains(": error:") || $0.hasPrefix("error:") || $0.contains("** BUILD FAILED **") }.filter { seen.insert($0).inserted }
        var out = ["The build failed after \(seconds) s (status \(status)), \(all.count) log lines."]
        out += errors.isEmpty ? all.suffix(shown) : errors.prefix(shown)
        if errors.count > shown { out.append("... and \(errors.count - shown) more error line(s) in the log.") }
        return out
    }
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
