import ErgonCatalog
import ErgonConnect
import ErgonScan
import ErgonVerify
import Foundation
import LocalAuthentication

/// Runs a program and waits at most `timeout` seconds. On a timeout the child is killed and
/// nil is returned, so `ergon doctor` can never hang on an app that opened a window.
func runWithTimeout(_ executable: String, _ arguments: [String], environment extra: [String: String], timeout: TimeInterval = 20) -> ProcessOutput? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
    process.standardInput = FileHandle.nullDevice
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { return nil }

    // Drain both pipes while the child runs, so a chatty one cannot block on a full pipe.
    final class Box: @unchecked Sendable { var data = Data() }
    let stdout = Box(), stderr = Box()
    let group = DispatchGroup()
    for (pipe, box) in [(out, stdout), (err, stderr)] {
        group.enter()
        DispatchQueue.global().async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if done.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        return nil
    }
    _ = group.wait(timeout: .now() + 2)
    return ProcessOutput(status: process.terminationStatus, stdout: String(decoding: stdout.data, as: UTF8.self),
                         stderr: String(decoding: stderr.data, as: UTF8.self))
}

func runDoctor(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--report", "--fix", "--clients", "--yes", "--dry-run"], values: ["--project", "--binary"])
    guard options.positional.isEmpty else { fail("ergon doctor takes no arguments\n\n" + usageForThisCommand(), code: 64) }
    let fixing = options.flags.contains("--fix")
    if !fixing, let extra = ["--clients", "--yes", "--dry-run"].first(where: options.flags.contains) {
        fail("\(extra) goes with --fix.", code: 64)
    }
    if options.flags.contains("--report"), fixing || options.flags.contains("--json") { fail("--report goes alone: it prints one text to paste.", code: 64) }
    if fixing, options.flags.contains("--json") { fail("--fix prints what it does as text. Run ergon doctor --json after it.", code: 64) }
    let catalog: URL
    do { catalog = try CatalogStore.standard().directory } catch { fail("Cannot find the catalog folder: \(error)", code: 70) }
    let binary = options.values["--binary"].map {
        URL(filePath: $0, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
    }
    let project = options.values["--project"] ?? FileManager.default.currentDirectoryPath
    // Where the app puts its live socket folder: ERGON_SOCKET_DIR when a run moved it, as the app itself reads it.
    // The same function `ergon verify --live` and `ergon call --live` use, so they cannot disagree.
    let socketBase = liveSocketBase()
    func check() -> [Finding] {
        var inputs = DoctorInputs(
            project: project,
            environment: .current(), ergon: ergonExecutablePath(), ergonVersion: "ergon \(ErgonScanner.version)",
            binary: binary, catalog: catalog, temporaryDirectory: socketBase, userID: getuid(),
            run: { runWithTimeout($0, $1, environment: $2) },
            // Asks whether a prompt could be shown. It shows none.
            deviceOwnerAvailable: { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) })
        // Containers follow the account record, not $HOME.
        inputs.accountHome = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) }
        return Doctor.run(inputs)
    }
    var findings = check()
    if options.flags.contains("--report") {
        let account = getpwuid(getuid())
        let accountHome = account.flatMap { $0.pointee.pw_dir }.map { String(cString: $0) }
        var machine = utsname()
        uname(&machine)
        let arch = withUnsafeBytes(of: &machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let xcode = runWithTimeout("/usr/bin/xcodebuild", ["-version"], environment: [:])?.stdout.split(separator: "\n").first.map(String.init)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let places = DoctorReport.Places(
            project: URL(filePath: project, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false),
            homes: [NSHomeDirectory()] + (accountHome.map { [$0] } ?? []) + (ProcessInfo.processInfo.environment["HOME"].map { [$0] } ?? []),
            temporary: [NSTemporaryDirectory(), catalog.path(percentEncoded: false)],
            user: account.flatMap { $0.pointee.pw_name }.map { String(cString: $0) })
        print(DoctorReport.render(findings, system: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(arch)" + (xcode.map { ", \($0)" } ?? ""), places: places))
        exit(findings.contains { $0.status == .failure } ? 1 : 0)
    }
    if options.flags.contains("--json") { printJSON(findings) } else { print(Doctor.render(findings)) }
    if fixing { findings = repair(findings, project: project, binary: binary, options: options, check: check) }
    exit(findings.contains { $0.status == .failure } ? 1 : 0)
}

/// `ergon doctor --fix`: shows each mechanical fix, runs the ones agreed to, and checks again.
/// A fix can uncover the next one (a build makes the app registrable), so it goes a few rounds.
private func repair(_ first: [Finding], project: String, binary: String?, options: Options, check: () -> [Finding]) -> [Finding] {
    let yes = options.flags.contains("--yes"), dryRun = options.flags.contains("--dry-run")
    var findings = first
    var declined: Set<[String]> = []
    var ran = 0
    for _ in 0..<4 {
        let plan = DoctorFix.plan(findings, project: project, clients: options.flags.contains("--clients"), binary: binary)
        let todo = plan.repairs.filter { !declined.contains($0.command) }
        if todo.isEmpty {
            for skipped in plan.skipped {
                print("Not run, because it edits an AI client's config file: \(skipped.line)   (pass --clients to include it)")
            }
            break
        }
        print("")
        print(dryRun ? "Fixes ergon doctor --fix would run, in this order:" : "Fixes, in this order:")
        for item in todo { print("  \(item.line)   [\(item.findings.joined(separator: ", "))]") }
        for skipped in plan.skipped { print("  not run without --clients (it edits an AI client's config file): \(skipped.line)") }
        if dryRun { return findings }
        var failed = false
        for item in todo {
            print("")
            if !yes {
                print("Run `\(item.line)`? [Y/n] ", terminator: "")
                fflush(stdout)
                let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
                guard let answer, answer.isEmpty || answer == "y" || answer == "yes" else {
                    print("Skipped.")
                    declined.insert(item.command)
                    continue
                }
            }
            print("$ \(item.line)")
            fflush(stdout)
            let process = Process()
            var command = item.command
            // `ergon connect` shows its diff and asks on its own; --yes here answers that too.
            if command.prefix(2) == ["ergon", "connect"], yes { command.append("--yes") }
            process.executableURL = URL(fileURLWithPath: command[0] == "ergon" ? ergonExecutablePath() : command[0])
            process.arguments = Array(command.dropFirst())
            do { try process.run() } catch { fail("Cannot run \(command[0]): \(error)") }
            process.waitUntilExit()
            ran += 1
            if process.terminationStatus != 0 {
                print("That exited with status \(process.terminationStatus). The fixes after it are not run.")
                declined.insert(item.command)
                failed = true
                break
            }
        }
        findings = check()
        if failed { break }
    }
    if ran > 0 {
        print("")
        print("After \(ran) fix(es):")
        print(Doctor.render(findings))
    } else if !dryRun {
        let open = findings.filter { $0.status == .failure || $0.status == .warning }
        if !open.isEmpty { print("\nNothing here has a fix a command can make. Each Fix line above says what to do.") }
    }
    return findings
}
