import Foundation
import PanelCore

// `panelctl <command>`: sends one command to the running Paneld and prints its answer.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("panelctl: \(message)\n".utf8))
    exit(3)
}

let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
let path = commandSocketPath()
guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { fail("the socket path is too long.") }
withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard connected == 0 else { fail("Paneld is not running.") }

let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
try handle.write(contentsOf: JSONEncoder().encode(ClientRequest(args: Array(CommandLine.arguments.dropFirst()))))
guard let data = try handle.readToEnd(), let answer = try? JSONDecoder().decode(ServerAnswer.self, from: data) else { fail("Paneld did not answer.") }
if !answer.stdout.isEmpty { print(answer.stdout) }
if !answer.stderr.isEmpty { FileHandle.standardError.write(Data((answer.stderr + "\n").utf8)) }
exit(answer.exitCode)
