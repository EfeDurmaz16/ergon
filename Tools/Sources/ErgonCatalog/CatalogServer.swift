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
    private let launcher: @Sendable (LaunchTarget) async throws -> Void
    private let socketReady: @Sendable (_ socket: String, _ since: Date) -> Bool
    private let launchTimeout: Duration

    /// - Parameters:
    ///   - environment: passed to every app process. The catalog's own caller decides it.
    ///   - notify: writes one server-initiated message line.
    ///   - callTimeout: how long a call may take. A write waits for a person in the app.
    ///   - launcher: opens a closed app for a write the user allowed with `--launch`.
    ///   - socketReady: whether the app's live socket was created since a time, so its `mcp` can relay.
    ///   - launchTimeout: how long to wait for that after opening the app.
    public init(
        store: CatalogStore, environment: [String: String], callTimeout: Duration = .seconds(600),
        notify: @escaping @Sendable (String) -> Void,
        log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
        openExecutables: @escaping @Sendable () -> Set<String> = RunningApps.openExecutables,
        launcher: @escaping @Sendable (LaunchTarget) async throws -> Void = AppLauncher.open,
        socketReady: @escaping @Sendable (String, Date) -> Bool = AppLauncher.socketCreated,
        launchTimeout: Duration = .seconds(30)
    ) {
        self.openExecutables = openExecutables
        self.launcher = launcher
        self.socketReady = socketReady
        self.launchTimeout = launchTimeout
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
            log("ergon catalog: client \(clientName.map { "\"\($0)\"" } ?? "without a name") connected.")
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
            return Self.unknownTool(id)
        }
        let arguments = params["arguments"] ?? .object([:])
        guard case .object = arguments else { return Self.failure(id, -32602, "Expected an arguments object") }
        let executable = RunningApps.resolved(app.command[0])
        if effect == .write, let launch = app.launch, !openExecutables().contains(executable) {
            if let refusal = await openApp(app, launch, executable: executable) {
                return Self.toolError(id, refusal.text, code: refusal.code)
            }
        }
        do {
            let process = try await process(for: app)
            // The app's own list decides the effect; a tool that changed effect since it was allowed is refused.
            guard let descriptor = try await process.tools()[tool], Self.effect(of: descriptor) == effect else {
                return Self.unknownTool(id)
            }
            var forwarded: [String: JSON] = ["name": .string(tool), "arguments": arguments]
            // The one client field an app acts on: the name a client gives one write, so its retry
            // is the same operation. Nothing else from the client's `_meta` is passed on.
            if let key = params["_meta"]?[Self.idempotencyKeyField] {
                forwarded["_meta"] = [Self.idempotencyKeyField: key]
            }
            let reply = try await process.request("tools/call", .object(forwarded), timeout: callTimeout)
            if case .object(let result)? = reply["result"] { return Self.success(id, result) }
            if case .object(let error)? = reply["error"] {
                return Self.encode(["jsonrpc": "2.0", "id": id, "error": .object(error)])
            }
            return Self.toolError(id, "\(app.name) sent a reply without a result.", code: ErrorCode.appUnreachable)
        } catch {
            log("ergon catalog: \(exposed) failed. \(error)")
            return Self.toolError(id, "\(app.name) did not answer. \(error)", code: ErrorCode.appUnreachable)
        }
    }

    /// Opens the closed app and waits until its live socket is new, then drops the app's `mcp`
    /// process, which decided at start that the app was closed. Nil when the app is ready.
    private func openApp(_ app: AllowedApp, _ launch: LaunchTarget, executable: String) async -> (code: String, text: String)? {
        let since = Date()
        log("ergon catalog: opening \(app.name) for a write (open \(launch.openArguments.joined(separator: " "))).")
        do {
            try await launcher(launch)
        } catch {
            return (ErrorCode.launchFailed, "Could not open \(app.name). Nothing ran. \(error)")
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: launchTimeout)
        while !socketReady(launch.socket, since) {
            guard clock.now < deadline else {
                return (
                    ErrorCode.launchTimeout,
                    "\(app.name) did not become ready within \(launchTimeout.components.seconds) s. Nothing ran. Open \(app.name) and try again."
                )
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The socket file appears at bind; give the app a moment to start listening.
        try? await Task.sleep(for: .milliseconds(200))
        open.insert(executable)
        if let stale = processes.removeValue(forKey: app.id) { await stale.stop() }
        return nil
    }

    private func process(for app: AllowedApp) async throws -> AppProcess {
        if let running = processes[app.id] {
            if running.isAlive, running.app.command == app.command { return running }
            processes[app.id] = nil
            await running.stop()
        }
        if let pending = starting[app.id] { return try await pending.value }
        let environment = environment
        let client = clientName
        let task = Task { () throws -> AppProcess in
            let process = AppProcess(app: app, environment: environment, client: client)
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
    /// Same field as `MCPServer.idempotencyKeyField` in ErgonMCP.
    static let idempotencyKeyField = "dev.ergon/idempotencyKey"

    /// The name an app is given for a client that reaches it through the catalog.
    public static func relayedName(_ client: String?) -> String { AppProcess.relayedName(client) }

    static let appsDescriptor: JSON = [
        "name": .string(appsTool),
        "description": """
            List the Mac apps this client may use through Ergon: id, name, how many tools each exposes, whether \
            the app is open, which tools are writes, and what a write does while the app is closed: \
            "fail" (the user must open the app first), "open" (Ergon opens the app, then the app asks the user), \
            "run" (the app's server handles it without the open app), or "none" (no writes allowed). \
            Every write still asks the user in the app.
            """,
        "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        "annotations": ["readOnlyHint": true],
        "outputSchema": [
            "type": "object", "required": ["value"], "additionalProperties": false,
            "properties": [
                "value": [
                    "type": "array",
                    "items": [
                        "type": "object", "additionalProperties": false,
                        "required": ["id", "name", "tools", "running", "writes", "writesWhenClosed"],
                        "properties": [
                            "id": ["type": "string"], "name": ["type": "string"],
                            "tools": ["type": "integer"], "running": ["type": "boolean"],
                            "writes": ["type": "array", "items": ["type": "string"]],
                            "writesWhenClosed": ["type": "string", "enum": ["fail", "open", "run", "none"]],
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
            let writes = app.tools.filter { $0.value == .write }.keys.sorted().compactMap {
                CatalogName.compose(app: app.id, tool: $0)
            }
            let whenClosed =
                writes.isEmpty ? "none" : app.launch != nil ? "open" : app.socket != nil ? "fail" : "run"
            return [
                "id": .string(app.id), "name": .string(app.name), "tools": .integer(Int64(app.tools.count)),
                "running": .bool(openNow.contains(RunningApps.resolved(app.command[0]))),
                "writes": .array(writes.map(JSON.string)), "writesWhenClosed": .string(whenClosed),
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

    /// A tool this client may not reach: not registered, not allowed, or changed since. The same
    /// JSON-RPC error an Ergon app sends for a name it does not serve, with a code in `data`.
    static func unknownTool(_ id: JSON) -> String {
        encode([
            "jsonrpc": "2.0", "id": id,
            "error": ["code": -32602, "message": "Unknown tool", "data": ["dev.ergon/error": ["code": .string(ErrorCode.unknownTool)]]],
        ])
    }

    static func failure(_ id: JSON, _ code: Int64, _ message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": .integer(code), "message": .string(message)]])
    }

    /// A failed call. `code` goes in `_meta["dev.ergon/error"].code`, the same place an Ergon app
    /// puts its own codes, so a client reads one contract.
    static func toolError(_ id: JSON, _ text: String, code: String? = nil) -> String {
        var result: [String: JSON] = ["isError": true, "content": [["type": "text", "text": .string(text)]]]
        if let code { result["_meta"] = ["dev.ergon/error": ["code": .string(code)]] }
        return success(id, result)
    }

    /// Codes for refusals the catalog itself makes. An app's own codes pass through unchanged.
    public enum ErrorCode {
        /// Not registered, not allowed for this client, or changed since it was allowed. A
        /// JSON-RPC error, so it is in `error.data`, not in `_meta`. Nothing ran.
        public static let unknownTool = "unknown_tool"
        /// `--launch`: `open` failed. Nothing ran.
        public static let launchFailed = "launch_failed"
        /// `--launch`: the app did not create its live socket in time. Nothing ran.
        public static let launchTimeout = "launch_timeout"
        /// The app's server did not answer or exited. A write may or may not have run: check the app.
        public static let appUnreachable = "app_unreachable"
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
