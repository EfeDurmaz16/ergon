import Foundation

/// The python that starts the fake servers. /usr/bin/python3 is a shim that asks xcrun for the
/// real interpreter on every start; on a busy runner dozens of those at once took longer than a
/// test's whole wait. The real one is found here without starting anything: a global like this
/// is set up once while every other test that touches it waits, and a process started from
/// there (reading its pipe to the end) held the whole test run on the hosted runner, where the
/// three test threads all waited on it. The developer folder comes from `DEVELOPER_DIR` or the
/// link `xcode-select` keeps.
let python: String = {
    let shim = "/usr/bin/python3"
    let environment = ProcessInfo.processInfo.environment
    var developer: [String] = []
    if let dir = environment["DEVELOPER_DIR"], !dir.isEmpty { developer.append(dir) }
    if let linked = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
        developer.append(linked)
    }
    developer.append("/Library/Developer/CommandLineTools")
    let candidates = developer.flatMap {
        ["\($0)/usr/bin/python3", "\($0)/Library/Frameworks/Python3.framework/Versions/Current/bin/python3"]
    }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? shim
}()
