import ErgonVerify
import Foundation

/// Which file an executable path names, and its version: device, inode, size and modification
/// time. An app update that replaces the bundle, or rewrites the binary, changes it.
struct ExecutableStamp: Equatable, Sendable {
    var device: Int64
    var inode: UInt64
    var size: Int64
    var modified: Double

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
    }
}

struct AppProcessError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// One allowed app's own MCP server (`<binary> mcp`), started on first use. Requests may overlap:
/// replies are matched by id. The app answers them in its own order and applies its own policy.
final class AppProcess: @unchecked Sendable {
    static let protocolVersion = "2025-11-25"

    let app: AllowedApp
    private let process: LineProcess
    private let lock = NSLock()
    private var pending: [Int64: CheckedContinuation<JSON, Error>] = [:]
    private var lastID: Int64 = 0
    private var ended: String?
    /// The descriptors from the app's last `tools/list`, by tool name.
    private var listed: [String: JSON]?
    /// From the app's `initialize` reply.
    private(set) var serverName: String?
    private(set) var sdkVersion: String?

    /// What the app is told the client is called. The app shows it in its approval prompt and
    /// writes it to its receipts.
    private let clientName: String

    /// The name an app sees for a client that reaches it through the catalog: the client's own
    /// name, cut to 20 characters so the whole text fits the 40 the prompt shows, and marked as
    /// arriving through the catalog. Without a visible name, the catalog alone.
    ///
    /// Control and format characters are dropped before the cut. The app drops them too, after
    /// it, so padding made of them would otherwise push the visible part of the name out.
    static func relayedName(_ client: String?) -> String {
        let visible = String(String.UnicodeScalarView((client ?? "").unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visible.isEmpty else { return "Ergon catalog" }
        return String(visible.prefix(20)).trimmingCharacters(in: .whitespaces) + " via Ergon catalog"
    }

    /// The executable's file identity when this process started. A different one later means the
    /// app was updated or replaced in place, so this process runs the old code.
    let stamp: ExecutableStamp?

    init(app: AllowedApp, environment: [String: String], client: String? = nil) {
        self.app = app
        stamp = ExecutableStamp(path: app.command[0])
        clientName = Self.relayedName(client)
        process = LineProcess(
            executable: URL(filePath: app.command[0]), arguments: Array(app.command.dropFirst()),
            environment: environment, directory: FileManager.default.temporaryDirectory)
    }

    var isAlive: Bool {
        lock.withLock { ended == nil } && process.isRunning
    }

    func start(timeout: Duration = .seconds(30)) async throws {
        do { try process.start() } catch { throw AppProcessError("\(app.name) could not be launched: \(error).") }
        Task.detached { [self] in await readLoop() }
        let reply = try await request(
            "initialize",
            [
                "protocolVersion": .string(Self.protocolVersion), "capabilities": .object([:]),
                "clientInfo": ["name": .string(clientName), "version": "1"],
            ], timeout: timeout)
        guard reply["result"] != nil else { throw AppProcessError("\(app.name) refused initialize: \(reply.compactText)") }
        lock.withLock {
            serverName = reply["result"]?["serverInfo"]?["name"]?.stringValue
            sdkVersion = reply["result"]?["_meta"]?["dev.ergon/sdk"]?["version"]?.stringValue
        }
        do {
            try process.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        } catch {
            throw AppProcessError("\(app.name) closed its input: \(error).")
        }
    }

    /// The app's tool descriptors, listed now.
    func listTools(timeout: Duration = .seconds(30)) async throws -> [String: JSON] {
        let reply = try await request("tools/list", .object([:]), timeout: timeout)
        guard let tools = reply["result"]?["tools"]?.arrayValue else {
            throw AppProcessError("\(app.name) sent no tool list: \(reply["error"]?.compactText ?? "no result").")
        }
        var byName: [String: JSON] = [:]
        for tool in tools { if let name = tool["name"]?.stringValue { byName[name] = tool } }
        lock.withLock { listed = byName }
        return byName
    }

    /// The last listed descriptors, or a fresh list.
    func tools() async throws -> [String: JSON] {
        if let cached = lock.withLock({ listed }) { return cached }
        return try await listTools()
    }

    /// Sends a request and returns the whole reply message, with `result` or `error`.
    func request(_ method: String, _ params: JSON, timeout: Duration) async throws -> JSON {
        let id: Int64 = lock.withLock {
            lastID += 1
            return lastID
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSON, Error>) in
            let failure: String? = lock.withLock {
                if let ended { return ended }
                pending[id] = continuation
                return nil
            }
            if let failure {
                continuation.resume(throwing: AppProcessError("\(app.name) stopped: \(failure)"))
                return
            }
            do {
                try process.send(["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params])
            } catch {
                take(id)?.resume(throwing: AppProcessError("\(app.name) closed its input: \(error)."))
                return
            }
            Task.detached { [self] in
                try? await Task.sleep(for: timeout)
                take(id)?.resume(
                    throwing: AppProcessError("\(app.name) did not answer \(method) within \(Int(timeout.seconds)) s."))
            }
        }
    }

    private func take(_ id: Int64) -> CheckedContinuation<JSON, Error>? {
        lock.withLock { pending.removeValue(forKey: id) }
    }

    private func readLoop() async {
        while true {
            let message: JSON
            do {
                message = try await process.next(timeout: .seconds(3600))
            } catch let error as LineError where error == .timeout {
                continue
            } catch {
                finish("\(error)")
                return
            }
            guard let fields = message.objectValue else { continue }
            if fields["method"] != nil {
                // A request from the app (only ping is expected). Notifications are dropped.
                if let id = fields["id"] {
                    let reply: JSON =
                        fields["method"] == "ping"
                        ? ["jsonrpc": "2.0", "id": id, "result": .object([:])]
                        : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported"]]
                    try? process.send(reply)
                }
                continue
            }
            guard case .integer(let id) = fields["id"] else { continue }
            take(id)?.resume(returning: message)
        }
    }

    private func finish(_ reason: String) {
        let waiting: [CheckedContinuation<JSON, Error>] = lock.withLock {
            if ended == nil { ended = reason }
            defer { pending = [:] }
            return Array(pending.values)
        }
        let tail = process.stderrLines(last: 3).joined(separator: " | ")
        for continuation in waiting {
            continuation.resume(
                throwing: AppProcessError("\(app.name) exited (\(reason))\(tail.isEmpty ? "" : ". stderr: \(tail)")"))
        }
    }

    var stderrTail: [String] { process.stderrLines(last: 5) }

    func stop() async {
        await process.shutdown(grace: .milliseconds(500))
    }
}
