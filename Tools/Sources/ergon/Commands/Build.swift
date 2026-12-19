import ErgonAdd
import ErgonScan
import Foundation

/// `ergon build`: runs the build line `ergon add` prints, so `call` and `verify` find the app.
func runBuild(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--print", "--clean", "--no-preflight", "--no-baseline", "--trust-plugins", "--trust-macros",
                                           "--accept-arguments"],
                        values: ["--project", "--stub"])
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
                      preflight: !options.flags.contains("--no-preflight"), baseline: !options.flags.contains("--no-baseline"),
                      trust: trustFlags(options.flags), acceptArguments: options.flags.contains("--accept-arguments")))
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
/// With `summary`, the build's own output goes to the log file instead of this terminal: an Xcode
/// build prints thousands of lines, and the ones that matter are the errors.
func buildApp(_ workspace: Workspace, _ manifest: ErgonManifest, printOnly: Bool = false, summary: Bool = false,
              stubs: [String] = [], preflight: Bool = true, baseline: Bool = true, trust: [String] = [],
              acceptArguments: Bool = false) -> Int32 {
    // What runs is an argument list, never a shell line: `command` is only shown.
    let command: String
    let argv: [String]
    var environment = ProcessInfo.processInfo.environment
    if manifest.target.kind == .swiftpm {
        argv = ["swift", "build", "--package-path", workspace.root]
        command = "swift build --package-path " + ReportRenderer.shellQuoted(workspace.root)
    } else if workspace.xcodeBuild(manifest) != nil {
        if let refusal = Workspace.xcodeTrustRefusal(manifest) { fail(refusal) }
        if !printOnly { approveArguments(workspace, manifest, accept: acceptArguments) }
        for entry in Workspace.xcodeTrustFlags where trust.contains(entry.flag) {
            note("This build skips this Mac's trust check for \(entry.what) (\(entry.flag), from \(entry.option)). Only pass it for code you trust.")
        }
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
        if let resolve = workspace.xcodeResolve(manifest, trust: trust), !printOnly {
            print(resolve.command)
            let status = run(resolve.arguments, environment: environment)
            guard status == 0 else { return status }
        }
        guard let build = workspace.xcodeBuild(manifest, trust: trust) else { fail("ergon.json names no Xcode target.") }
        for line in build.notes { note(line) }
        command = build.command
        argv = build.arguments
    } else {
        fail("ergon.json names no Xcode project to build. Build the app in Xcode, then pass --binary to call and verify.")
    }
    print(command)
    fflush(stdout)
    if printOnly { return 0 }
    let swiftpm = manifest.target.kind == .swiftpm
    guard !swiftpm || summary else { return run(argv, environment: environment) }

    // An Xcode build's log sits with its build cache, outside the source tree.
    let folder = swiftpm ? workspace.root + "/.build" : workspace.xcodeBuildFolder
    let log = folder + (swiftpm ? "/ergon-build.log" : "/last-build.log")
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    if summary {
        print("Building. The full log is in \(log)")
        fflush(stdout)
    }
    let started = Date()
    let status = run(argv, environment: environment, log: log, echo: !summary)
    if summary {
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        for line in BuildSummary.lines(log: text, status: status, seconds: Int(Date().timeIntervalSince(started))) { print(line) }
    }
    guard !swiftpm else { return status }
    let size = workspace.xcodeBuildCacheSize().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "empty"
    FileHandle.standardError.write(Data("Build cache: \(workspace.xcodeBuildFolder) (\(size)). `ergon build --clean` removes it.\n".utf8))
    guard status != 0 else { return status }

    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    for line in workspace.xcodeBuildFailureNotes(log: text) { note(line) }
    note("The whole build log: \(log)")
    if baseline { buildWithoutErgon(workspace, arguments: argv, environment: environment) }
    return status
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

/// Builds a copy of the project with everything `ergon add` changed taken out again, and says
/// whether the failure is the project's or comes from Ergon's changes. The developer's folder is
/// only read: the copy (an APFS clone, so cheap) and its build live in a temporary folder that
/// is removed afterwards.
private func buildWithoutErgon(_ workspace: Workspace, arguments: [String], environment: [String: String]) {
    let manager = FileManager.default
    // Removed afterwards, and also when ergon stops early: Ctrl-C, a signal, or a failure exit.
    guard let base = try? TemporaryFolders.make("ergon-baseline") else {
        note("No temporary folder for a copy without Ergon's changes, so this run cannot say whether the failure is the project's own.")
        return
    }
    defer { TemporaryFolders.remove(base) }
    var copy = base + "/" + (workspace.root as NSString).lastPathComponent
    note("Building a copy without Ergon's changes once, to see where the failure is (--no-baseline skips this)...")
    do {
        guard run(["/bin/cp", "-cR", workspace.root, base + "/"], environment: environment, log: nil, echo: false) == 0 else {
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
    let line = Workspace.baselineArguments(arguments, buildFolder: workspace.xcodeBuildFolder, root: workspace.root,
                                           copy: copy, output: base + "/build")
    let log = base + "/build.log"
    let status = run(line, environment: environment, log: log, echo: false)
    if status == 0 {
        note("Without Ergon's changes the project builds, so the failure comes from what ergon added. Please report it, with the log named above.")
    } else {
        let saved = workspace.xcodeBuildFolder + "/without-ergon.log"
        try? manager.removeItem(atPath: saved)
        try? manager.copyItem(atPath: log, toPath: saved)
        note("Without Ergon's changes the project fails to build too, so the failure is in the project or in this Mac's setup (Xcode version, tools, dependencies), not in what ergon added. That build's log: \(saved). The copy held only \(workspace.root); a project that reaches outside that folder can fail in the copy for that reason alone.")
    }
}

/// Shows the arguments in ergon.json that pick a compiler, linker, toolchain, settings file or
/// output folder, and asks once for each new set. With `accept`, or once approved, it goes on;
/// with no one to ask (CI, no terminal) it stops with the fix rather than wait.
private func approveArguments(_ workspace: Workspace, _ manifest: ErgonManifest, accept: Bool) {
    let pending = workspace.xcodeArgumentsToApprove(manifest)
    guard !pending.isEmpty else { return }
    let list = pending.map { "  " + $0 }.joined(separator: "\n")
    if accept {
        note("Building with these arguments from ergon.json (--accept-arguments):\n" + list)
    } else {
        let environment = ProcessInfo.processInfo.environment
        guard isatty(STDIN_FILENO) != 0, environment["CI"] == nil else {
            fail("ergon.json's \"xcodebuildArguments\" choose what runs or where the build writes:\n\(list)\nNo one is here to approve them, so nothing was built. Check them, then run ergon build --accept-arguments (in CI: add --accept-arguments to the build step).")
        }
        print("ergon.json's \"xcodebuildArguments\" choose what runs or where the build writes:\n\(list)\nBuild with them? They are asked again when they change. [y/N] ", terminator: "")
        fflush(stdout)
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else { fail("Nothing was built.") }
    }
    do { try workspace.approveXcodeArguments(manifest) } catch { note("The approval could not be kept (\(error)); the next build asks again.") }
}

/// The xcodebuild trust flags that `--trust-plugins` and `--trust-macros` in `flags` stand for.
func trustFlags(_ flags: Set<String>) -> [String] {
    Workspace.xcodeTrustFlags.filter { flags.contains($0.option) }.map(\.flag)
}

private func note(_ line: String) {
    FileHandle.standardError.write(Data("note: \(line)\n".utf8))
}

/// Runs `arguments` as a process, with no shell in between: the first element is the program
/// (found on the PATH of `environment` when it has no slash), the rest are its arguments as they
/// are. Output goes to this terminal, and with `log` also into that file (both, with `echo`).
/// Returns the exit status.
func run(_ arguments: [String], environment: [String: String], log: String? = nil, echo: Bool = true) -> Int32 {
    guard let program = arguments.first else { return 0 }
    let process = Process()
    if program.contains("/") {
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = Array(arguments.dropFirst())
    } else {
        // env looks the name up on the PATH it is given and execs it: no shell reads anything.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["--"] + arguments
    }
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    var file: FileHandle?
    if let log {
        FileManager.default.createFile(atPath: log, contents: nil)
        file = FileHandle(forWritingAtPath: log)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let sink = file
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            sink?.write(data)
            if echo { FileHandle.standardOutput.write(data) }
        }
    } else if !echo {
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }
    do { try process.run() } catch { fail("Cannot run \(program): \(error)") }
    TemporaryFolders.running(process.processIdentifier)
    process.waitUntilExit()
    TemporaryFolders.running(0)
    if let pipe = process.standardOutput as? Pipe {
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        file?.write(rest)
        if echo { FileHandle.standardOutput.write(rest) }
    }
    try? file?.close()
    return process.terminationStatus
}
