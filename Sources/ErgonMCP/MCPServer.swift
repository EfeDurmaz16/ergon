import Ergon
import Foundation

/// A single stdio peer. The host chooses the tools and owns all write confirmations.
@MainActor
public final class MCPServer {
    public enum ConfigurationError: Error, Equatable {
        case invalidSelection
        case unsupportedTool(String)
    }

    private enum Handshake { case new, initializing, ready }
    private var handshake = Handshake.new
    private let engine: Ergon
    private let tools: [Capability]
    private let confirmWrite: @MainActor @Sendable (Approval) async -> Bool
    private var writing = false
    private let modern = "2026-07-28"
    private let legacy = "2025-11-25"
    private let info: JSONValue = .object(["name": .string("ergon"), "version": .string("0.1.0")])
    private let features: JSONValue = .object(["tools": .object([:])])

    public convenience init(toolsets: [Toolset], exposing names: Set<String>, receiptsURL: URL) throws {
        try self.init(toolsets: toolsets, exposing: names, allowingWrites: [], receiptsURL: receiptsURL) { _ in false }
    }

    /// Confirm each staged write out of band. Never take the decision from the MCP peer.
    public init(
        toolsets: [Toolset], exposing reads: Set<String>, allowingWrites writes: Set<String>, receiptsURL: URL,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool
    ) throws {
        self.confirmWrite = confirmWrite
        guard reads.isDisjoint(with: writes) else { throw ConfigurationError.invalidSelection }
        let names = reads.union(writes)
        let catalog = try CapabilityCatalog(toolsets: toolsets)
        tools = catalog.capabilities.filter { names.contains($0.name) }.sorted { $0.name < $1.name }
        guard !names.isEmpty, tools.count == names.count else { throw ConfigurationError.invalidSelection }
        for tool in tools {
            guard tool.effect == (writes.contains(tool.name) ? .approval : .read),
                tool.name.wholeMatch(of: /[A-Za-z0-9_.-]{1,128}/) != nil,
                Self.supports(tool.inputSchema)
            else { throw ConfigurationError.unsupportedTool(tool.name) }
        }
        let selected = toolsets.compactMap { $0.selecting(names) }
        engine = try Ergon(
            tools: selected.flatMap(\.tools), dynamicTools: selected.flatMap(\.dynamicTools),
            receiptsURL: receiptsURL)
    }

    /// Pass one JSON-RPC line at a time. Notifications do not produce responses.
    public func handle(_ line: String) async -> String? {
        guard let value = JSONValue(jsonString: line) else { return failure(.null, -32700, "Parse error") }
        guard case .object(let request) = value, request["jsonrpc"] == .string("2.0"),
            let method = request["method"]?.stringValue
        else {
            return failure(.null, -32600, "Invalid request")
        }
        guard let id = request["id"] else {
            if method == "notifications/initialized", handshake == .initializing { handshake = .ready }
            return nil
        }
        switch id {
        case .string: break
        case .number(let n) where abs(n) <= 9_007_199_254_740_991 && n.rounded() == n: break
        default: return failure(.null, -32600, "Invalid request ID")
        }
        guard case .object(let params) = request["params"] ?? .object([:]),
            case .object(let meta) = params["_meta"] ?? .object([:])
        else {
            return failure(id, -32602, "Invalid params")
        }
        let version = meta["io.modelcontextprotocol/protocolVersion"]
        let versions: JSONValue = .array([.string(modern), .string(legacy)])
        var result: [String: JSONValue] = [:]
        if let version {
            guard version == .string(modern) else {
                return failure(
                    id, -32022, "Unsupported protocol version",
                    data: .object(["supported": versions, "requested": version]))
            }
            guard case .object = meta["io.modelcontextprotocol/clientCapabilities"] else {
                return failure(id, -32602, "Missing client capabilities")
            }
            result["resultType"] = .string("complete")
            result["_meta"] = .object(["io.modelcontextprotocol/serverInfo": info])
            if method == "server/discover" || method == "tools/list" {
                result["ttlMs"] = .number(0)
                result["cacheScope"] = .string("private")
            }
        } else if method == "initialize" {
            guard handshake == .new, params["protocolVersion"]?.stringValue != nil,
                case .object = params["capabilities"], case .object(let client) = params["clientInfo"],
                client["name"]?.stringValue != nil, client["version"]?.stringValue != nil
            else {
                return failure(id, -32602, "Invalid initialization")
            }
            handshake = .initializing
            return success(id, ["protocolVersion": .string(legacy), "capabilities": features, "serverInfo": info])
        } else if method == "ping" {
            return success(id, [:])
        } else if handshake != .ready {
            return failure(id, -32002, "Server not initialized")
        }

        switch method {
        case "server/discover" where version != nil:
            result["supportedVersions"] = versions
            result["capabilities"] = features
        case "tools/list":
            guard params["cursor"] == nil else { return failure(id, -32602, "Invalid cursor") }
            result["tools"] = .array(tools.map(Self.describe))
        case "tools/call":
            guard let name = params["name"]?.stringValue, let tool = tools.first(where: { $0.name == name }) else {
                return failure(id, -32602, "Unknown tool")
            }
            guard case .object(let arguments) = params["arguments"] ?? .object([:]) else {
                return failure(id, -32602, "Expected an arguments object")
            }
            let text: String
            if !Self.accepts(arguments, schema: tool.inputSchema) {
                result["isError"] = .bool(true)
                text = "Arguments do not match the tool schema."
            } else if tool.effect == .approval {
                guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }) else {
                    return failure(id, -32602, "Unexpected write parameters")
                }
                let outcome = await write(name, arguments: .object(arguments))
                text = outcome.text
                if outcome.isError { result["isError"] = .bool(true) }
            } else {
                do {
                    let output = try await engine.invokeTool(
                        named: name, argumentsJSON: JSONValue.object(arguments).jsonString)
                    if let schema = tool.outputSchema, Self.supportsOutput(schema) {
                        guard let value = Self.structuredValue(output, schema: schema) else {
                            throw ConfigurationError.unsupportedTool(name)
                        }
                        result["structuredContent"] = .object(["value": value])
                    }
                    text = output
                } catch {
                    result["isError"] = .bool(true)
                    text = "Tool call failed."
                }
            }
            result["content"] = .array([.object(["type": .string("text"), "text": .string(text)])])
        default: return failure(id, -32601, "Method not found")
        }
        return success(id, result)
    }

    // A root object works with both revisions. Keep text for older clients and all writes.
    private static func describe(_ tool: Capability) -> JSONValue {
        var description: [String: JSONValue] = [
            "name": .string(tool.name), "description": .string(tool.description),
            "inputSchema": tool.inputSchema,
            "annotations": .object(
                tool.effect == .read
                    ? ["readOnlyHint": .bool(true)]
                    : [
                        "readOnlyHint": .bool(false), "destructiveHint": .bool(true), "idempotentHint": .bool(false),
                    ]),
        ]
        if tool.effect == .read, let schema = tool.outputSchema, supportsOutput(schema) {
            description["outputSchema"] = .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("value")]), "properties": .object(["value": schema]),
            ])
        }
        return .object(description)
    }

    private static func supportsOutput(_ schema: JSONValue) -> Bool {
        guard case .object(let fields) = schema, let type = fields["type"]?.stringValue else { return false }
        if type == "array", fields.count == 2, let item = fields["items"] { return supportsOutput(item) }
        return fields.count == 1 && ["string", "boolean", "integer", "number"].contains(type)
    }

    private static func structuredValue(_ text: String, schema: JSONValue) -> JSONValue? {
        guard case .object(let fields) = schema else { return nil }
        if fields["type"] == .string("string") { return .string(text) }
        func matches(_ value: JSONValue, _ schema: JSONValue) -> Bool {
            guard case .object(let fields) = schema else { return false }
            switch (fields["type"]?.stringValue, value) {
            case ("integer", .number(let n)): return Int.decodeActionInput(.number(n)) != nil
            case ("number", .number(let n)): return n.isFinite
            case ("boolean", .bool), ("string", .string): return true
            case ("array", .array(let values)):
                guard let item = fields["items"] else { return false }
                return values.allSatisfy { matches($0, item) }
            default: return false
            }
        }
        guard let value = JSONValue(jsonString: text), matches(value, schema) else { return nil }
        return value
    }

    private func write(_ name: String, arguments: JSONValue) async -> (text: String, isError: Bool) {
        // MainActor can be reentered while the host is presenting its confirmation UI.
        guard !writing else { return ("Another write is pending.", true) }
        writing = true
        defer { writing = false }
        do {
            _ = try await engine.invokeTool(named: name, argumentsJSON: arguments.jsonString)
            guard engine.pendingApprovals.count == 1, let action = engine.pendingApprovals.first,
                action.toolName == name
            else { throw ConfigurationError.unsupportedTool(name) }

            // The engine reuses a prior success. Do not prompt again or leak the old result.
            let prior = await engine.receipts().last {
                ($0.decision == .approved || $0.decision == .autoRun) && $0.idempotencyKey == action.idempotencyKey
            }
            switch prior?.outcome {
            case .success:
                try await engine.deny(action.id)
                return ("Duplicate write. Already completed, no new execution.", true)
            case .pending:
                try await engine.deny(action.id)
                return ("Previous write unresolved. No new execution.", true)
            default: break
            }

            guard !Task.isCancelled, await confirmWrite(action), !Task.isCancelled else {
                try await engine.deny(action.id)
                return ("Write denied by host.", true)
            }
            let receipt = try await engine.approve(action.id)
            guard case .success(let text) = receipt.outcome else { return ("Write failed.", true) }
            return (text, false)
        } catch {
            for action in engine.pendingApprovals { _ = try? await engine.deny(action.id) }
            return ("Write outcome could not be verified.", true)
        }
    }

    private func success(_ id: JSONValue, _ result: [String: JSONValue]) -> String {
        JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": .object(result)]).jsonString
    }

    private func failure(_ id: JSONValue, _ code: Double, _ message: String, data: JSONValue? = nil) -> String {
        var error: [String: JSONValue] = ["code": .number(code), "message": .string(message)]
        error["data"] = data
        return JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "error": .object(error)]).jsonString
    }

    // DynamicTool receives untyped JSON, so accept only schemas we can enforce at this boundary.
    private static func supports(_ schema: JSONValue) -> Bool {
        guard case .object(let root) = schema, case .object(let fields) = root["properties"] else { return false }
        return fields.values.allSatisfy {
            guard case .object(let field) = $0, let type = field["type"]?.stringValue else { return false }
            return ["string", "boolean", "integer", "number"].contains(type)
                && field.keys.allSatisfy {
                    ["type", "description", "title", "minimum", "maximum", "enum"].contains($0)
                }
        }
    }

    private static func accepts(_ args: [String: JSONValue], schema: JSONValue) -> Bool {
        guard case .object(let root) = schema, case .object(let fields) = root["properties"],
            case .array(let required) = root["required"] ?? .array([]),
            required.allSatisfy({ args.keys.contains($0.stringValue ?? "") })
        else { return false }
        return args.allSatisfy { key, value in
            guard case .object(let field) = fields[key] else { return false }
            if case .array(let choices) = field["enum"], !choices.contains(value) { return false }
            switch (field["type"]?.stringValue, value) {
            case ("string", .string), ("boolean", .bool): return true
            case ("integer", .number(let n)), ("number", .number(let n)):
                if field["type"] == .string("integer"), n.rounded() != n || abs(n) > 9_007_199_254_740_991 {
                    return false
                }
                return n.isFinite && n >= (field["minimum"]?.doubleValue ?? -.infinity)
                    && n <= (field["maximum"]?.doubleValue ?? .infinity)
            default: return false
            }
        }
    }
}
