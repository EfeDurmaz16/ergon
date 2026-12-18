import ErgonCatalog
import ErgonConnect
import ErgonScan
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
    let options = parse(arguments, flags: ["--json"], values: ["--project", "--binary"])
    guard options.positional.isEmpty else { fail("ergon doctor takes no arguments\n\n" + usage, code: 64) }
    let catalog: URL
    do { catalog = try CatalogStore.standard().directory } catch { fail("Cannot find the catalog folder: \(error)", code: 70) }
    let binary = options.values["--binary"].map {
        URL(filePath: $0, relativeTo: URL.currentDirectory()).standardizedFileURL.path(percentEncoded: false)
    }
    let inputs = DoctorInputs(
        project: options.values["--project"] ?? FileManager.default.currentDirectoryPath,
        environment: .current(), ergon: ergonExecutablePath(), ergonVersion: "ergon \(ErgonScanner.version)",
        binary: binary, catalog: catalog, temporaryDirectory: NSTemporaryDirectory(), userID: getuid(),
        run: { runWithTimeout($0, $1, environment: $2) },
        // Asks whether a prompt could be shown. It shows none.
        deviceOwnerAvailable: { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) })
    let findings = Doctor.run(inputs)
    if options.flags.contains("--json") { printJSON(findings) } else { print(Doctor.render(findings)) }
    exit(findings.contains { $0.status == .failure } ? 1 : 0)
}
