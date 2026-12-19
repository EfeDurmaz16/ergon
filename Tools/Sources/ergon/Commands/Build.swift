import ErgonAdd
import ErgonScan
import Foundation

/// `ergon build`: runs the build line `ergon add` prints, so `call` and `verify` find the app.
func runBuild(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--print", "--clean", "--no-preflight", "--no-baseline"], values: ["--project", "--stub"])
    guard options.positional.isEmpty else { fail("ergon build takes no tool name\n\n" + usageForThisCommand(), code: 64) }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        if options.flags.contains("--clean") {
            let folder = workspace.xcodeBuildFolder
            print(try workspace.removeXcodeBuildCache() ? "Removed \(folder)" : "No build cache at \(folder)")
            exit(0)
        }
        guard let manifest = try workspace.loadManifest() else { fail("No ergon.json in \(workspace.root). Run ergon add first.") }
        let stubs = (options.values["--stub"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        exit(buildApp(workspace, manifest, printOnly: options.flags.contains("--print"), stubs: stubs,
                      preflight: !options.flags.contains("--no-preflight"), baseline: !options.flags.contains("--no-baseline")))
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
}

/// Builds the app the way ergon.json says and returns the build's exit status. Used by
/// `ergon build` and by `ergon init`.
///
/// For an Xcode app: what will certainly stop the build on this Mac is reported first and the
/// build does not start (`preflight`); `stubs` are code-checking tools (SwiftLint) that a
/// stand-in replaces for this build only; and when the build fails, a copy of the project without
/// Ergon's changes is built once (`baseline`) to say whether the failure is the project's own.
///
/// With `summary`, the build's own output goes to a log file: an Xcode build prints thousands
/// of lines, and the ones that matter are the errors. `ergon init` builds this way.
func buildApp(_ workspace: Workspace, _ manifest: ErgonManifest, printOnly: Bool = false, summary: Bool = false,
              stubs: [String] = [], preflight: Bool = true, baseline: Bool = true) -> Int32 {
    let command: String
    var environment = ProcessInfo.processInfo.environment
    if manifest.target.kind == .swiftpm {
        command = "swift build --package-path " + ReportRenderer.shellQuoted(workspace.root)
    } else if workspace.xcodeBuild(manifest) != nil {
        if !stubs.isEmpty {
            do {
                let folder = try workspace.xcodeStubFolder(stubs)
                environment["PATH"] = folder + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
                note("\(stubs.joined(separator: ", ")) \(stubs.count == 1 ? "is" : "are") replaced for this build by a stand-in that does nothing (\(folder)). The project is unchanged.")
            } catch { fail("\(error)") }
        }
        if preflight {
            let problems = workspace.xcodePreflight(manifest, stubs: Set(stubs))
            if !problems.isEmpty {
                var lines = ["The build cannot work on this Mac yet:"]
                for problem in problems { lines += ["  - " + problem.problem, "    " + problem.fix] }
                lines.append("Then run ergon build again. `ergon build --no-preflight` builds anyway.")
                FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
                return 65
            }
        }
        // Resolve packages first, so a binary framework (Sparkle) can change the line.
        if let resolve = workspace.xcodeResolveCommand(manifest), !printOnly {
            print(resolve)
            let status = shell(resolve, environment: environment)
            guard status == 0 else { return status }
        }
        guard let build = workspace.xcodeBuild(manifest) else { fail("ergon.json names no Xcode target.") }
        for line in build.notes { note(line) }
        command = build.command
    } else {
        fail("ergon.json names no Xcode project to build. Build the app in Xcode, then pass --binary to call and verify.")
    }
    print(command)
    fflush(stdout)
    if printOnly { return 0 }
    let xcode = manifest.target.kind != .swiftpm
    if summary {
        let folder = xcode ? workspace.xcodeBuildFolder : workspace.root + "/.build"
        let log = folder + (xcode ? "/last-build.log" : "/ergon-build.log")
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        print("Building. The full log is in \(log)")
        fflush(stdout)
        let started = Date()
        let status = shell("( \(command) ) > \(ReportRenderer.shellQuoted(log)) 2>&1", environment: environment)
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        for line in BuildSummary.lines(log: text, status: status, seconds: Int(Date().timeIntervalSince(started))) { print(line) }
        guard xcode, status != 0 else { return status }
        for line in workspace.xcodeBuildFailureNotes(log: text) { note(line) }
        if baseline { buildWithoutErgon(workspace, command: command, environment: environment) }
        return status
    }
    guard xcode else { return shell(command, environment: environment) }

    let log = workspace.xcodeBuildFolder + "/last-build.log"
    try? FileManager.default.createDirectory(atPath: workspace.xcodeBuildFolder, withIntermediateDirectories: true)
    let status = shell("set -o pipefail; ( \(command) ) 2>&1 | tee \(ReportRenderer.shellQuoted(log))", environment: environment)
    let size = workspace.xcodeBuildCacheSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "empty"
    FileHandle.standardError.write(Data("Build cache: \(workspace.xcodeBuildFolder) (\(size)). `ergon build --clean` removes it.\n".utf8))
    guard status != 0 else { return status }

    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    for line in workspace.xcodeBuildFailureNotes(log: text) { note(line) }
    note("The whole build log: \(log)")
    if baseline { buildWithoutErgon(workspace, command: command, environment: environment) }
    return status
}

/// Builds a copy of the project with everything `ergon add` changed taken out again, and says
/// whether the failure is the project's or comes from Ergon's changes. The developer's folder is
/// only read: the copy (an APFS clone, so cheap) and its build live in a temporary folder that
/// is removed afterwards.
private func buildWithoutErgon(_ workspace: Workspace, command: String, environment: [String: String]) {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("ergon-baseline-\(UUID().uuidString)").path
    defer { try? manager.removeItem(atPath: base) }
    var copy = base + "/" + (workspace.root as NSString).lastPathComponent
    note("Building a copy without Ergon's changes once, to see where the failure is (--no-baseline skips this)...")
    do {
        try manager.createDirectory(atPath: base, withIntermediateDirectories: true)
        guard shell("cp -cR \(ReportRenderer.shellQuoted(workspace.root)) \(ReportRenderer.shellQuoted(base + "/"))", environment: environment, quiet: true) == 0 else {
            throw AddError("could not copy the project")
        }
        let clean = try Workspace(root: copy)
        copy = clean.root
        let plan = try clean.planRemoveAll(force: true)
        try clean.apply(plan.changes, manifest: plan.manifest)
    } catch {
        note("The copy without Ergon's changes could not be made (\(error)), so this run cannot say whether the failure is the project's own.")
        return
    }
    // The same line, pointed at the copy and at a build folder of its own.
    let line = command
        .replacingOccurrences(of: workspace.xcodeBuildFolder, with: base + "/build")
        .replacingOccurrences(of: workspace.root + "/", with: copy + "/")
    let log = base + "/build.log"
    let status = shell("( \(line) ) > \(ReportRenderer.shellQuoted(log)) 2>&1", environment: environment, quiet: true)
    if status == 0 {
        note("Without Ergon's changes the project builds, so the failure comes from what ergon added. Please report it, with the log named above.")
    } else {
        let saved = workspace.xcodeBuildFolder + "/without-ergon.log"
        try? manager.removeItem(atPath: saved)
        try? manager.copyItem(atPath: log, toPath: saved)
        note("Without Ergon's changes the project fails to build too, so the failure is in the project or in this Mac's setup (Xcode version, tools, dependencies), not in what ergon added. That build's log: \(saved). The copy held only \(workspace.root); a project that reaches outside that folder can fail in the copy for that reason alone.")
    }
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

private func note(_ line: String) {
    FileHandle.standardError.write(Data("note: \(line)\n".utf8))
}

/// Runs `command` with /bin/sh, output to this terminal unless `quiet`, and returns its exit status.
private func shell(_ command: String, environment: [String: String]? = nil, quiet: Bool = false) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    if let environment { process.environment = environment }
    if quiet {
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }
    do { try process.run() } catch { fail("Cannot run /bin/sh: \(error)") }
    process.waitUntilExit()
    return process.terminationStatus
}
