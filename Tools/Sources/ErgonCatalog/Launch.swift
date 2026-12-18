import Darwin
import Foundation

/// How `ergon catalog mcp` opens a closed app for a write allowed with `--launch`.
public enum AppLauncher {
    /// `/usr/bin/open` with ``LaunchTarget/openArguments``. Returns when `open` exits.
    ///
    /// Not `open -g`: the approval prompt is a sheet on the app's window, and the sheet does not
    /// bring the app forward by itself (only the standalone panel, for an app without a visible
    /// window, activates). Opened in the background, the prompt would wait behind other windows.
    @Sendable public static func open(_ target: LaunchTarget) async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/open")
        process.arguments = target.openArguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else { throw CatalogError("open \(target.openArguments.joined(separator: " ")) exited with \(status).") }
    }

    /// True when something accepts a connection on `socket`: the app is up and its live server
    /// listens. The probe connects and closes at once; the app serves several clients, so this
    /// takes no slot from a real one. A stale socket file left by a crash refuses, so it is false.
    /// A path longer than `sun_path` (a sandboxed app's container) is reached by its file name
    /// from inside its directory, as `LiveSocket` in ErgonMCP does.
    @Sendable public static func socketAccepts(_ socket: String) -> Bool {
        let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        var name = socket
        var directory: String?
        if socket.utf8.count >= capacity {
            guard let slash = socket.lastIndex(of: "/"), slash != socket.startIndex else { return false }
            directory = String(socket[..<slash])
            name = String(socket[socket.index(after: slash)...])
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(name.utf8)
        guard bytes.count < capacity else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)  // Never leak the probe into an app this process opens.
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        func connect() -> Bool {
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            } == 0
        }
        guard let directory else { return connect() }
        directoryLock.lock()
        defer { directoryLock.unlock() }
        guard let saved = getcwd(nil, 0) else { return false }
        defer { free(saved) }
        guard chdir(directory) == 0 else { return false }
        let accepted = connect()
        _ = chdir(saved)
        return accepted
    }

    private static let directoryLock = NSLock()
}
