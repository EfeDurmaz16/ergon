import Foundation

/// How `ergon catalog mcp` opens a closed app for a write allowed with `--launch`.
public enum AppLauncher {
    /// `/usr/bin/open -b <bundle id>`, or `open <app path>`. Returns when `open` exits.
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

    /// True when `socket` is a socket created at or after `since`. A launching app removes a stale
    /// socket and binds a new one, so a fresh file means it is up. It does not connect: a probe
    /// would take the app's one live connection.
    @Sendable public static func socketCreated(_ socket: String, since: Date) -> Bool {
        var info = stat()
        guard lstat(socket, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { return false }
        let created = Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9
        return created >= since.timeIntervalSince1970 - 1
    }
}
