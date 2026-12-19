#if canImport(Darwin)
import Darwin
@testable import ErgonMCP
import Foundation
import Testing

/// Evidence for the socket directory rules: the path is refused unless `ergon-<uid>` is a real
/// directory, owned by this user, with no group or other bits.
struct SocketDirectoryTests {
    private let base = URL(filePath: "/tmp/ergon-dir-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private var directory: String { base.appending(path: "ergon-\(getuid())").path }

    @Test func aSymlinkedDirectoryIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let elsewhere = base.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: directory, withDestinationPath: elsewhere.path)
        #expect(throws: LiveSocket.Failure.unsafeDirectory(directory)) { try LiveSocket.path(for: "App", in: base) }
    }

    @Test func aDirectoryOthersCanEnterIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        #expect(throws: LiveSocket.Failure.unsafeDirectory(directory)) { try LiveSocket.path(for: "App", in: base) }
    }

    @Test func aNameCannotLeaveTheDirectory() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let path = try LiveSocket.path(for: "../../etc/x", in: base)
        #expect(path == directory + "/....etcx-\(LiveSocket.key(forExecutable: LiveSocket.ownExecutable)).sock")
    }
}
#endif
