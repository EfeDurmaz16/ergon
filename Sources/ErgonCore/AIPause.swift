import Foundation

/// A switch that stops every AI call to the app until it is turned back on. Bind it to a menu
/// item or a button:
///
///     Toggle("Pause AI access", isOn: Binding(
///         get: { AIPause.isPaused(app: "Timesheet") },
///         set: { try? AIPause.set($0, app: "Timesheet") }))
///
/// The switch is an empty file named `paused` next to the receipt log, so it holds for every
/// process that serves the app, including a client's own `<App> mcp`, and it stays set when
/// the app quits. While it is set, each call fails with the code `paused` and a sentence that
/// says where to resume. Tools stay listed. It is the user's quick stop, not a security
/// boundary: a program running as the user can remove the file.
public enum AIPause {
    /// The name of the empty file that is the switch. It sits in the folder of the receipt log.
    public static let fileName = "paused"

    /// Whether the switch is set in `directory`, the folder of the receipt log. Anything at that
    /// name counts, a link too.
    public static func isPaused(in directory: URL) -> Bool {
        var info = stat()
        // Anything at that name counts, a link too: when in doubt, stay paused.
        return lstat(directory.appending(path: fileName).path, &info) == 0
    }

    /// Sets or clears the switch in `directory`, making the folder when it is missing. Setting it
    /// twice, or clearing it when it is not set, is not an error. Throws when the file cannot be
    /// made or removed.
    public static func set(_ paused: Bool, in directory: URL) throws {
        let url = directory.appending(path: fileName)
        if paused {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let fd = open(url.path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 || isPaused(in: directory) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            if fd >= 0 { close(fd) }
        } else if unlink(url.path) != 0, errno != ENOENT {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    /// The same switch, found by the app's name as `MCPServer.serveIfRequested(name:)` got it.
    public static func isPaused(app name: String, receiptsDirectory: URL? = nil) -> Bool {
        isPaused(in: AccessSettings.directory(for: name, override: receiptsDirectory))
    }

    /// Sets or clears the switch for the app of that name. Pass `receiptsDirectory` only when the
    /// app serves with its own receipts folder.
    public static func set(_ paused: Bool, app name: String, receiptsDirectory: URL? = nil) throws {
        try set(paused, in: AccessSettings.directory(for: name, override: receiptsDirectory))
    }
}
