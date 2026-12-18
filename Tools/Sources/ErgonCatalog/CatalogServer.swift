import ErgonVerify
import Foundation

/// `ergon catalog mcp`: one stdio MCP server that lists the tools of every allowed app as
/// `<app id>__<tool>` and forwards each call, unchanged, to that app's own `mcp` process.
///
/// The aggregator only decides which app and tool may be reached. Everything else stays in the
/// app: input limits and checks run in the app's server, a write still goes through the app's
/// in-app approval (its `mcp` relays to the running app), and receipts are the app's. Arguments
/// and results pass through untouched.
///
/// The allowlist is read from disk on every list and call, so `ergon catalog deny` takes effect on
/// the next call. When the allowlist or a registration changes, the server sends
/// `notifications/tools/list_changed` and stops processes of apps that are no longer allowed.
public actor CatalogServer {
    public static let serverName = "ergon-catalog"
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    private let store: CatalogStore
    private let environment: [String: String]
    private let notify: @Sendable (String) -> Void
    private let log: @Sendable (String) -> Void
    private let callTimeout: Duration
    private var processes: [String: AppProcess] = [:]
    private var starting: [String: Task<AppProcess, Error>] = [:]
    private var initialized = false
    private var fingerprint: Data
    /// `clientInfo.name` from `initialize`, which selects per-client grants.
    private(set) var clientName: String?
    /// Executables of allowed apps that are open, from the last check.
    private var open: Set<String> = []
    private let openExecutables: @Sendable () -> Set<String>

    /// - Parameters:
    ///   - environment: passed to every app process. The catalog's own caller decides it.
    ///   - notify: writes one server-initiated message line.
    ///   - callTimeout: how long a call may take. A write waits for a person in the app.
    public init(
        store: CatalogStore, environment: [String: String], callTimeout: Duration = .seconds(600),
        notify: @escaping @Sendable (String) -> Void,
        log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
        openExecutables: @escaping @Sendable () -> Set<String> = RunningApps.openExecutables
    ) {
        self.openExecutables = openExecutables
        self.store = store
        self.environment = environment
        self.callTimeout = callTimeout
        self.notify = notify
        self.log = log
        fingerprint = store.fingerprint()
        let executables = Set(
            ((try? CatalogPolicy.allowed(entries: store.entries().apps, list: store.allowList())) ?? []).map {
                RunningApps.resolved($0.command[0])
            })
        open = openExecutables().intersection(executables)
    }

    /// One JSON-RPC line in, at most one line out.
    public func handle(_ line: String) async -> String? {
        guard let message = try? JSON.parse(line), let fields = message.objectValue else {
            return Self.failure(.null, -32700, "Parse error")
        }
        guard fields["jsonrpc"] == "2.0", let method = fields["method"]?.stringValue else {
            return Self.failure(fields["id"] ?? .null, -32600, "Invalid request")
        }
        guard let id = fields["id"] else {
            if method == "notifications/initialized" { initialized = true }
            return nil
        }
        let params = fields["params"]?.objectValue ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? ""
            clientName = params["clientInfo"]?["name"]?.stringValue
            return Self.success(
                id,
                [
                    "protocolVersion": .string(Self.versions.contains(requested) ? requested : Self.versions[0]),
                    "capabilities": ["tools": ["listChanged": true]],
                    "serverInfo": ["name": .string(Self.serverName), "version": "0.1.0"],
                    "instructions": .string("""
                        Actions of local Mac apps the user allowed with `ergon catalog allow`. Each tool is named \
                        <app>__<tool>. Each app checks its own inputs and asks the user in the app before any write. \
                        `\(Self.appsTool)` lists the apps and whether each is open.
                        """),
                ])
        case "ping":
            return Self.success(id, [:])
        case "tools/list":
            return Self.success(id, ["tools": .array(await listTools())])
        case "tools/call":
            return await call(id: id, params: params)
        default:
            return Self.failure(id, -32601, "Method not found")
        }
    }

    // MARK: - Listing

    private func allowedApps() -> [AllowedApp] {
        do {
            return CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList(), client: clientName)
        } catch {
            log("ergon catalog: \(error). Serving no apps.")
            return []
        }
    }

    /// Each allowed app's allowed tools, renamed. An app that fails to start is left out and
    /// logged, so one broken app does not hide the others.
    private func listTools() async -> [JSON] {
        var listed: [JSON] = [Self.appsDescriptor]
        for app in allowedApps() {
            do {
                let tools = try await process(for: app).listTools()
                for (name, descriptor) in tools.sorted(by: { $0.key < $1.key }) {
                    guard let effect = app.tools[name], Self.effect(of: descriptor) == effect,
                        let exposed = CatalogName.compose(app: app.id, tool: name),
                        case .object(var fields) = descriptor
                    else { continue }
                    fields["name"] = .string(exposed)
                    fields["description"] = .string("[\(app.name)] " + (fields["description"]?.stringValue ?? ""))
                    fields["title"] = nil
                    listed.append(.object(fields))
                }
            } catch {
                log("ergon catalog: \(app.id) left out of the list. \(error)")
            }
        }
        return listed
    }

    static func effect(of descriptor: JSON) -> Effect {
        descriptor["annotations"]?["readOnlyHint"] == .bool(true) ? .read : .write
    }

    // MARK: - Calling

    private func call(id: JSON, params: [String: JSON]) async -> String {
        if params["name"]?.stringValue == Self.appsTool { return Self.success(id, await appsResult()) }
        guard let exposed = params["name"]?.stringValue, let (appID, tool) = CatalogName.parse(exposed),
            let app = allowedApps().first(where: { $0.id == appID }), let effect = app.tools[tool]
        else {
            return Self.failure(id, -32602, "Unknown tool")
        }
        let arguments = params["arguments"] ?? .object([:])
        guard case .object = arguments else { return Self.failure(id, -32602, "Expected an arguments object") }
        do {
            let process = try await process(for: app)
            // The app's own list decides the effect; a tool that changed effect since it was allowed is refused.
            guard let descriptor = try await process.tools()[tool], Self.effect(of: descriptor) == effect else {
                return Self.failure(id, -32602, "Unknown tool")
            }
            let reply = try await process.request(
                "tools/call", ["name": .string(tool), "arguments": arguments], timeout: callTimeout)
            if case .object(let result)? = reply["result"] { return Self.success(id, result) }
            if case .object(let error)? = reply["error"] {
                return Self.encode(["jsonrpc": "2.0", "id": id, "error": .object(error)])
            }
            return Self.toolError(id, "\(app.name) sent a reply without a result.")
        } catch {
            log("ergon catalog: \(exposed) failed. \(error)")
            return Self.toolError(id, "\(app.name) did not answer. \(error)")
        }
    }

    private func process(for app: AllowedApp) async throws -> AppProcess {
        if let running = processes[app.id] {
            if running.isAlive, running.app.command == app.command { return running }
            processes[app.id] = nil
            await running.stop()
        }
        if let pending = starting[app.id] { return try await pending.value }
        let environment = environment
        let task = Task { () throws -> AppProcess in
            let process = AppProcess(app: app, environment: environment)
            do {
                try await process.start()
            } catch {
                await process.stop()
                throw error
            }
            return process
        }
        starting[app.id] = task
        defer { starting[app.id] = nil }
        let process = try await task.value
        processes[app.id] = process
        return process
    }

    // MARK: - The catalog's own tool

    /// Not `<app>__<tool>`: app ids never contain `_`, so no app tool can take this name.
    public static let appsTool = "ergon_apps"

    static let appsDescriptor: JSON = [
        "name": .string(appsTool),
        "description": "List the Mac apps this client may use through Ergon: id, name, how many tools each exposes, and whether the app is open.",
        "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        "annotations": ["readOnlyHint": true],
        "outputSchema": [
            "type": "object", "required": ["value"], "additionalProperties": false,
            "properties": [
                "value": [
                    "type": "array",
                    "items": [
                        "type": "object", "additionalProperties": false,
                        "required": ["id", "name", "tools", "running"],
                        "properties": [
                            "id": ["type": "string"], "name": ["type": "string"],
                            "tools": ["type": "integer"], "running": ["type": "boolean"],
                        ],
                    ],
                ]
            ],
        ],
    ]

    /// Counts come from the grant, not from starting each app, so this call launches nothing.
    private func appsResult() async -> [String: JSON] {
        let openNow = openExecutables()
        let apps: [JSON] = allowedApps().map { app in
            [
                "id": .string(app.id), "name": .string(app.name), "tools": .integer(Int64(app.tools.count)),
                "running": .bool(openNow.contains(RunningApps.resolved(app.command[0]))),
            ]
        }
        let value = JSON.array(apps)
        return ["structuredContent": ["value": value], "content": [["type": "text", "text": .string(value.compactText)]]]
    }

    // MARK: - Changes

    /// Call periodically. When what is exposed may have changed, stops processes of apps that are
    /// no longer allowed and tells the client to list again.
    ///
    /// An allowed app opening or quitting also counts: its `mcp` process is restarted on next use,
    /// because an app's `mcp` decides once at launch whether to relay to the open app (writes
    /// with in-app approval) or serve reads itself.
    public func checkForChanges() async {
        let current = store.fingerprint()
        let apps = allowedApps()
        let openNow = openExecutables()
        let executables = Set(apps.map { RunningApps.resolved($0.command[0]) })
        let opened = openNow.intersection(executables)
        guard current != fingerprint || opened != open else { return }
        let toggled = opened.symmetricDifference(open)
        fingerprint = current
        open = opened
        let allowed = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (id, process) in processes
        where allowed[id] != process.app || toggled.contains(RunningApps.resolved(process.app.command[0])) {
            processes[id] = nil
            await process.stop()
        }
        if initialized { notify(Self.encode(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])) }
    }

    public func shutdown() async {
        for process in processes.values { await process.stop() }
        processes = [:]
    }

    // MARK: - Frames

    static func encode(_ value: JSON) -> String { value.compactText }

    static func success(_ id: JSON, _ result: [String: JSON]) -> String {
        encode(["jsonrpc": "2.0", "id": id, "result": .object(result)])
    }

    static func failure(_ id: JSON, _ code: Int64, _ message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": .integer(code), "message": .string(message)]])
    }

    static func toolError(_ id: JSON, _ text: String) -> String {
        success(id, ["isError": true, "content": [["type": "text", "text": .string(text)]]])
    }
}

extension CatalogServer {
    /// Serves stdin and stdout until stdin closes.
    public static func serve(store: CatalogStore, environment: [String: String]) async {
        signal(SIGPIPE, SIG_IGN)
        let output = LineOutput()
        let server = CatalogServer(store: store, environment: environment, notify: { output.write($0) })
        let poll = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await server.checkForChanges()
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for await line in standardInputLines() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                group.addTask {
                    if let reply = await server.handle(line) { output.write(reply) }
                }
            }
        }
        poll.cancel()
        await server.shutdown()
    }
}

/// Serialized writes to stdout, one message per line.
final class LineOutput: @unchecked Sendable {
    private let lock = NSLock()
    func write(_ line: String) {
        lock.withLock {
            do {
                try FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
            } catch {
                exit(0)  // The client went away.
            }
        }
    }
}

/// Reads stdin on its own thread so the cooperative pool stays free.
func standardInputLines() -> AsyncStream<String> {
    AsyncStream { continuation in
        let thread = Thread {
            while let line = readLine(strippingNewline: true) { continuation.yield(line) }
            continuation.finish()
        }
        thread.start()
    }
}
