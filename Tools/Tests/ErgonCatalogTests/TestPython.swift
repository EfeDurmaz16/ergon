import Foundation

/// The python that starts the fake servers. /usr/bin/python3 is a shim that asks xcrun for the
/// real interpreter on every start; on a busy runner dozens of those at once took longer than a
/// test's whole wait. It is asked once here, and every test starts the interpreter itself.
let python: String = {
    let shim = "/usr/bin/python3"
    guard FileManager.default.isExecutableFile(atPath: shim) else { return shim }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: shim)
    process.arguments = ["-I", "-c", "import sys; print(sys._base_executable or sys.executable)"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return shim }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return process.terminationStatus == 0 && FileManager.default.isExecutableFile(atPath: path) ? path : shim
}()
