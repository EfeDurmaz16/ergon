import Foundation

/// Folders that exist only while one ergon command runs (the build without Ergon's changes, the
/// tool stand-ins for --stub). They are removed when the command ends, however it ends: normally,
/// through `exit` (a failure message), or on Ctrl-C or a termination signal.
public enum TemporaryFolders {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var paths: Set<String> = []
    nonisolated(unsafe) private static var child: pid_t = 0
    nonisolated(unsafe) private static var sources: [DispatchSourceSignal] = []
    nonisolated(unsafe) private static var installed = false

    /// Makes a new empty folder in the temporary directory, removed when the command ends.
    public static func make(_ prefix: String) throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        register(path)
        return path
    }

    public static func register(_ path: String) {
        installCleanup()
        lock.withLock { _ = paths.insert(path) }
    }

    /// Removes one folder now.
    public static func remove(_ path: String) {
        lock.withLock { _ = paths.remove(path) }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Removes every registered folder.
    public static func removeAll() {
        let all = lock.withLock { () -> Set<String> in
            defer { paths = [] }
            return paths
        }
        for path in all { try? FileManager.default.removeItem(atPath: path) }
    }

    /// The folders not removed yet.
    public static var registered: Set<String> { lock.withLock { paths } }

    /// The process running now, which a signal stops before the folders go.
    public static func running(_ pid: pid_t) { lock.withLock { child = pid } }

    /// Once per process: remove the folders at exit, and on SIGINT, SIGTERM or SIGHUP stop the
    /// running child, remove them, then end with that signal as before.
    static func installCleanup() {
        let first = lock.withLock { () -> Bool in
            defer { installed = true }
            return !installed
        }
        guard first else { return }
        atexit { TemporaryFolders.removeAll() }
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                let pid = lock.withLock { child }
                if pid > 0 { kill(pid, number) }
                removeAll()
                signal(number, SIG_DFL)
                kill(getpid(), number)
            }
            source.resume()
            lock.withLock { sources.append(source) }
        }
    }
}
