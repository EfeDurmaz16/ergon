import Foundation

/// A connection to `ergon catalog mcp`: every Mac app the user allowed for this client, through
/// one MCP server over stdio. The contract it follows is docs/clients.md.
public actor ErgonCatalogClient {
    static let protocolVersion = "2025-11-25"
    static let appsTool = "ergon_apps"
    static let separator = "__"
    static let errorField = "dev.ergon/error"
    static let writeField = "dev.ergon/write"
    static let needsAppField = "dev.ergon/needsApp"
    static let keyField = "dev.ergon/idempotencyKey"
    static let correlationField = "dev.ergon/correlationId"

    /// One element per `notifications/tools/list_changed`: list again with `tools()` or `apps()`.
    /// Finishes when the client closes or the catalog exits.
    public nonisolated let listChanges: AsyncStream<Void>
    private let changes: AsyncStream<Void>.Continuation

    private let process: Process
    private let input: FileHandle
    private let timeout: Duration
    private var nextID: Int64 = 0
    private var pending: [Int64: CheckedContinuation<JSONValue, Error>] = [:]
    private var ended: String?
    private var reader: Task<Void, Never>?

    /// Starts `<command> catalog mcp` and runs `initialize`.
    ///
    /// - Parameters:
    ///   - command: the `ergon` binary. Nil looks for `ergon` on `PATH`.
    ///   - environment: the catalog's environment. Nil inherits this process's.
    ///   - clientName: sent as `clientInfo.name`. Per-client grants match it, and the app's
    ///     approval prompt shows it.
    ///   - timeout: how long one request may take. A write waits for a person, so keep it above
    ///     the app's prompt timeout (300 s by default).
    public static func connect(
        command: URL? = nil, environment: [String: String]? = nil, clientName: String, clientVersion: String = "1",
        timeout: Duration = .seconds(600)
    ) async throws -> ErgonCatalogClient {
        guard let executable = command ?? findOnPath("ergon", environment: environment ?? ProcessInfo.processInfo.environment) else {
            throw ErgonClientError.transport("Cannot find ergon on PATH. Pass its location as command.")
        }
        let client = try ErgonCatalogClient(executable: executable, environment: environment, timeout: timeout)
        await client.startReading()
        do {
            _ = try await client.request("initialize", [
                "protocolVersion": .string(protocolVersion), "capabilities": [:],
                "clientInfo": ["name": .string(clientName), "version": .string(clientVersion)],
            ])
            try await client.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        } catch {
            await client.close()
            throw error
        }
        return client
    }

    private init(executable: URL, environment: [String: String]?, timeout: Duration) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["catalog", "mcp"]
        if let environment { process.environment = environment }
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ErgonClientError.transport("Cannot start \(executable.path(percentEncoded: false)) catalog mcp: \(error)")
        }
        self.process = process
        input = stdin.fileHandleForWriting
        self.timeout = timeout
        (listChanges, changes) = AsyncStream.makeStream(of: Void.self)
        output = stdout.fileHandleForReading
    }

    private let output: FileHandle

    private func startReading() {
        let output = output
        reader = Task { [weak self] in
            do {
                for try await line in output.bytes.lines where !line.isEmpty {
                    await self?.receive(line)
                }
            } catch {}
            await self?.end("ergon catalog mcp exited.")
        }
    }

    // MARK: - The contract

    /// The apps this client may use, from `ergon_apps`. Starts no app.
    public func apps() async throws -> [ErgonApp] {
        let result = try await call(Self.appsTool)
        guard let items = result.value?.arrayValue else {
            throw ErgonClientError.protocolError(code: 0, message: "ergon_apps returned no list.")
        }
        return items.compactMap { item in
            guard let id = item["id"]?.stringValue, let name = item["name"]?.stringValue else { return nil }
            return ErgonApp(
                id: id, name: name, tools: item["tools"]?.intValue ?? 0, running: item["running"]?.boolValue ?? false,
                writes: item["writes"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                writesWhenClosed: WritesWhenClosed(item["writesWhenClosed"]?.stringValue ?? ""),
                installed: item["installed"]?.boolValue ?? true)
        }
    }

    /// The allowed app tools, without `ergon_apps`.
    public func tools() async throws -> [ErgonTool] {
        let result = try await request("tools/list", [:])
        return (result["tools"]?.arrayValue ?? []).compactMap(Self.tool)
    }

    static func tool(_ descriptor: JSONValue) -> ErgonTool? {
        guard let name = descriptor["name"]?.stringValue, let split = name.range(of: separator) else { return nil }
        let effect: Effect = descriptor["annotations"]?["readOnlyHint"] == .bool(true) ? .read : .write
        let rules = descriptor["_meta"]?[writeField].map {
            WriteRules(
                approval: $0["approval"]?.stringValue, duplicates: $0["duplicates"]?.stringValue,
                windowSeconds: $0["windowSeconds"]?.intValue, clientKey: $0["clientKey"]?.boolValue ?? false)
        }
        return ErgonTool(
            name: name, appID: String(name[..<split.lowerBound]), toolName: String(name[split.upperBound...]),
            description: descriptor["description"]?.stringValue ?? "", inputSchema: descriptor["inputSchema"] ?? [:],
            outputSchema: descriptor["outputSchema"], effect: effect, writeRules: rules,
            needsApp: descriptor["_meta"]?[needsAppField]?.boolValue ?? false)
    }

    /// The resources of the apps this client may use, such as each app's about page. Starts each
    /// allowed app's server, as `tools()` does, and never opens an app.
    public func resources() async throws -> [ErgonResource] {
        let result = try await request("resources/list", [:])
        return (result["resources"]?.arrayValue ?? []).compactMap { item in
            guard let uri = item["uri"]?.stringValue, let name = item["name"]?.stringValue else { return nil }
            return ErgonResource(
                uri: uri, name: name, title: item["title"]?.stringValue, description: item["description"]?.stringValue,
                mimeType: item["mimeType"]?.stringValue)
        }
    }

    /// Reads one resource by its catalog address.
    /// - Throws: `ErgonClientError.refused` with `unknownResource`, `appMissing` or `appUnreachable`.
    public func readResource(_ uri: String) async throws -> [ErgonResourceContents] {
        let result = try await request("resources/read", ["uri": .string(uri)])
        return (result["contents"]?.arrayValue ?? []).compactMap { item in
            guard let uri = item["uri"]?.stringValue else { return nil }
            return ErgonResourceContents(uri: uri, mimeType: item["mimeType"]?.stringValue, text: item["text"]?.stringValue)
        }
    }

    /// Calls a tool by its catalog name. A write waits until the user decides in the app.
    ///
    /// - Parameter idempotencyKey: names this operation, so a retry with the same key is the same
    ///   write and comes back as `duplicate` if the first one ran. Use it on writes whose
    ///   `writeRules.clientKey` is true.
    /// - Parameter correlationId: one id for every call of one turn, written into each receipt
    ///   the call produces in whichever app it runs, so `ergon log --correlation` finds them all.
    ///   1 to 128 visible ASCII characters.
    /// - Throws: `ErgonClientError`; a refusal carries its code.
    public func call(
        _ tool: String, arguments: [String: JSONValue] = [:], idempotencyKey: String? = nil, correlationId: String? = nil
    ) async throws -> ErgonResult {
        var params: [String: JSONValue] = ["name": .string(tool), "arguments": .object(arguments)]
        var meta: [String: JSONValue] = [:]
        if let idempotencyKey { meta[Self.keyField] = .string(idempotencyKey) }
        if let correlationId { meta[Self.correlationField] = .string(correlationId) }
        if !meta.isEmpty { params["_meta"] = .object(meta) }
        let result = try await request("tools/call", params)
        let text = (result["content"]?.arrayValue ?? []).compactMap { item -> String? in
            item["type"] == "text" ? item["text"]?.stringValue : nil
        }.joined(separator: "\n")
        if result["isError"] == .bool(true) {
            if let error = result["_meta"]?[Self.errorField], let code = error["code"]?.stringValue {
                throw ErgonClientError.refused(ErgonErrorCode(code), message: text, details: error)
            }
            throw ErgonClientError.failed(message: text)
        }
        let structured = result["structuredContent"]
        return ErgonResult(structuredContent: structured, value: structured?["value"], text: text)
    }

    /// Closes the catalog's input and waits a moment for it to exit.
    public func close() async {
        guard ended == nil else { return }
        try? input.close()
        let process = process
        for _ in 0..<50 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { process.terminate() }
        end("The client is closed.")
        reader?.cancel()
    }

    // MARK: - JSON-RPC

    private func send(_ frame: JSONValue) throws {
        if let ended { throw ErgonClientError.transport(ended) }
        var data = try frame.encoded()
        data.append(0x0A)
        do {
            try input.write(contentsOf: data)
        } catch {
            throw ErgonClientError.transport("Cannot write to ergon catalog mcp: \(error)")
        }
    }

    /// The `result` of a request, or a thrown `ErgonClientError` for a JSON-RPC error.
    private func request(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        nextID += 1
        let id = nextID
        try send(["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": .object(params)])
        let timeout = timeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.expire(id, method)
        }
        defer { timer.cancel() }
        let reply = try await withCheckedThrowingContinuation { pending[id] = $0 }
        if let error = reply["error"] {
            let message = error["message"]?.stringValue ?? ""
            if let code = error["data"]?[Self.errorField]?["code"]?.stringValue {
                throw ErgonClientError.refused(ErgonErrorCode(code), message: message, details: error["data"]?[Self.errorField])
            }
            throw ErgonClientError.protocolError(code: error["code"]?.intValue ?? 0, message: message)
        }
        return reply["result"] ?? .object([:])
    }

    private func receive(_ line: String) {
        guard let message = try? JSONValue.parse(Data(line.utf8)) else { return }
        if let id = message["id"]?.intValue, message["method"] == nil {
            pending.removeValue(forKey: Int64(id))?.resume(returning: message)
        } else if message["method"] == "notifications/tools/list_changed" {
            changes.yield()
        }
    }

    private func expire(_ id: Int64, _ method: String) {
        pending.removeValue(forKey: id)?.resume(throwing: ErgonClientError.transport("\(method) got no answer within \(timeout)."))
    }

    private func end(_ reason: String) {
        if ended == nil { ended = reason }
        for continuation in pending.values { continuation.resume(throwing: ErgonClientError.transport(reason)) }
        pending = [:]
        changes.finish()
    }

    private static func findOnPath(_ name: String, environment: [String: String]) -> URL? {
        for folder in (environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(filePath: String(folder)).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) { return candidate }
        }
        return nil
    }
}
