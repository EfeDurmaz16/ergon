@_exported import ErgonCore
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
    private let runtime: ActionRuntime
    private let tools: [ActionRuntime.Action]
    private let confirmWrite: @MainActor @Sendable (Approval) async -> Bool
    private let deviceOwner: DeviceOwnerCheck
    /// True while a write waits for its decision or runs.
    package private(set) var writing = false
    /// Set when the peer stops sending. Queued reads are still answered, but no new write starts,
    /// because nobody may be left to receive its result.
    package var inputClosed = false
    /// When set, every tool call fails with this text before anything runs. The `mcp` relay
    /// uses it when the app it fronts is not running.
    package var unavailableMessage: String?
    /// When set, writes stay listed but every write call fails with this text before anything
    /// runs, while reads are served. The `mcp` relay uses it to serve reads while the app is closed.
    package var writesUnavailableMessage: String?
    private let modern = "2026-07-28"
    private let legacy = "2025-11-25"
    /// The Ergon SDK version, also sent as `_meta["dev.ergon/sdk"]` so tooling can detect mismatches.
    public nonisolated static let sdkVersion = "0.1.0"
    private let info: JSONValue
    /// The name given at init, also `serverInfo.name`.
    package let name: String
    private let sdk: JSONValue = .object(["version": .string(MCPServer.sdkVersion)])
    private let features: JSONValue = .object(["tools": .object([:])])

    /// Publish selected reads. Nothing outside `names` can be listed or called.
    /// Receipts keep SHA-256 digests of arguments and results unless `receiptContent` is `.full`.
    public convenience init(
        name: String = "ergon", actions: [DynamicTool], exposing names: Set<String>, receiptsURL: URL,
        receiptContent: ReceiptContent = .digests
    ) throws {
        try self.init(
            name: name, actions: actions, exposing: names, allowingWrites: [], receiptsURL: receiptsURL,
            receiptContent: receiptContent
        ) { _ in false }
    }

    /// Confirm each staged write out of band. Never take the decision from the MCP peer.
    /// `name` is reported as `serverInfo.name`, so a client can tell apps apart.
    public init(
        name: String = "ergon", actions: [DynamicTool], exposing reads: Set<String>,
        allowingWrites writes: Set<String>, receiptsURL: URL, receiptContent: ReceiptContent = .digests,
        deviceOwner: DeviceOwnerCheck = .localAuthentication,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool
    ) throws {
        self.deviceOwner = deviceOwner
        info = .object(["name": .string(name), "version": .string(MCPServer.sdkVersion)])
        self.name = name
        self.confirmWrite = confirmWrite
        guard reads.isDisjoint(with: writes) else { throw ConfigurationError.invalidSelection }
        let names = reads.union(writes)
        // Validate every registered action first, so a duplicate name cannot widen the selection.
        let catalog = try ActionRuntime.describe(actions)
        tools = catalog.filter { names.contains($0.name) }.sorted { $0.name < $1.name }
        guard !names.isEmpty, tools.count == names.count else { throw ConfigurationError.invalidSelection }
        for tool in tools {
            guard tool.effect == (writes.contains(tool.name) ? .irreversible : .read),
                tool.name.wholeMatch(of: /[A-Za-z0-9_.-]{1,128}/) != nil,
                InputValidation.supports(tool.inputSchema)
            else { throw ConfigurationError.unsupportedTool(tool.name) }
        }
        runtime = try ActionRuntime(
            actions: actions.filter { names.contains($0.name) }, receiptsURL: receiptsURL, content: receiptContent)
    }

    /// Forget the legacy handshake, for a new peer on the same server.
    func resetSession() {
        handshake = .new
        inputClosed = false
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
            result["_meta"] = .object(["io.modelcontextprotocol/serverInfo": info, "dev.ergon/sdk": sdk])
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
            return success(
                id,
                [
                    "protocolVersion": .string(legacy), "capabilities": features, "serverInfo": info,
                    "_meta": .object(["dev.ergon/sdk": sdk]),
                ])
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
            if let unavailableMessage {
                result["isError"] = .bool(true)
                text = unavailableMessage
            } else if tool.effect == .irreversible, let writesUnavailableMessage {
                result["isError"] = .bool(true)
                text = writesUnavailableMessage
            } else if let problem = InputValidation.violation(arguments, schema: tool.inputSchema) {
                result["isError"] = .bool(true)
                text = "Arguments do not match the tool schema: " + problem
            } else if tool.effect == .irreversible {
                guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }) else {
                    return failure(id, -32602, "Unexpected write parameters")
                }
                let outcome = await write(name, arguments: .object(arguments))
                text = outcome.text
                if outcome.isError { result["isError"] = .bool(true) }
            } else {
                do {
                    let output = try await runtime.invoke(
                        named: name, argumentsJSON: JSONValue.object(arguments).jsonString)
                    if let schema = tool.outputSchema, Self.supportsOutput(schema) {
                        guard let value = Self.structuredValue(output, schema: schema) else {
                            throw ConfigurationError.unsupportedTool(name)
                        }
                        result["structuredContent"] = .object(["value": value])
                    }
                    text = output
                } catch let rejected as InputRejected {
                    result["isError"] = .bool(true)
                    text = rejected.reason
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
    private static func describe(_ tool: ActionRuntime.Action) -> JSONValue {
        var description: [String: JSONValue] = [
            "name": .string(tool.name),
            "description": .string(
                tool.approval == .deviceOwner
                    ? tool.description + " Each call needs the user's approval in the app and then Touch ID or the account password."
                    : tool.description),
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

    // Results are checked before they leave, so publish only schemas this file can check:
    // scalars, arrays of them, and objects of those nested at most one level, any of them nullable.
    private static func supportsOutput(_ schema: JSONValue, depth: Int = 0) -> Bool {
        guard case .object(let fields) = schema, let (type, _) = outputType(fields["type"]) else { return false }
        switch type {
        case "string", "boolean", "integer", "number":
            return fields.count == 1
        case "array":
            guard fields.count == 2, let item = fields["items"] else { return false }
            return supportsOutput(item, depth: depth)
        case "object":
            guard depth < 2, Set(fields.keys) == ["type", "properties", "required", "additionalProperties"],
                fields["additionalProperties"] == .bool(false), case .object(let properties) = fields["properties"],
                case .array(let required) = fields["required"]
            else { return false }
            let names = required.compactMap(\.stringValue)
            return names.count == required.count && Set(names).count == names.count
                && Set(names).isSubset(of: properties.keys)
                && properties.allSatisfy { isValidName($0.key) && supportsOutput($0.value, depth: depth + 1) }
        default:
            return false
        }
    }

    /// A type name, or a type name and "null" in either order.
    private static func outputType(_ value: JSONValue?) -> (String, nullable: Bool)? {
        switch value {
        case .string(let type)?: return (type, false)
        case .array(let types)? where types.count == 2 && types.contains(.string("null")):
            guard let type = types.first(where: { $0 != .string("null") })?.stringValue else { return nil }
            return (type, true)
        default: return nil
        }
    }

    private static func structuredValue(_ text: String, schema: JSONValue) -> JSONValue? {
        guard case .object(let fields) = schema else { return nil }
        if fields["type"] == .string("string") { return .string(text) }
        func matches(_ value: JSONValue, _ schema: JSONValue) -> Bool {
            guard case .object(let fields) = schema, let (type, nullable) = outputType(fields["type"]) else {
                return false
            }
            switch (type, value) {
            case (_, .null): return nullable
            case ("integer", .number(let n)): return Int.decodeActionInput(.number(n)) != nil
            case ("number", .number(let n)): return n.isFinite
            case ("boolean", .bool), ("string", .string): return true
            case ("array", .array(let values)):
                guard let item = fields["items"] else { return false }
                return values.allSatisfy { matches($0, item) }
            case ("object", .object(let object)):
                guard case .object(let properties) = fields["properties"],
                    case .array(let required) = fields["required"],
                    required.allSatisfy({ object.keys.contains($0.stringValue ?? "") })
                else { return false }
                return object.allSatisfy { key, value in properties[key].map { matches(value, $0) } ?? false }
            default: return false
            }
        }
        guard let value = JSONValue(jsonString: text), matches(value, schema) else { return nil }
        return value
    }

    private func write(_ name: String, arguments: JSONValue) async -> (text: String, isError: Bool) {
        // MainActor can be reentered while the host is presenting its confirmation UI.
        guard !inputClosed else { return ("The client closed its input. Write not run.", true) }
        guard !writing else { return ("Another write is pending.", true) }
        writing = true
        defer { writing = false }
        do {
            let action: Approval
            do {
                action = try await runtime.stage(named: name, argumentsJSON: arguments.jsonString)
            } catch ActionRuntime.InvocationError.alreadyCompleted {
                // Do not prompt again or leak the old result.
                return ("Duplicate write. The same call already ran recently, so it was not run again.", true)
            } catch ActionRuntime.InvocationError.unresolved {
                return ("Previous write unresolved. No new execution.", true)
            } catch let rejected as InputRejected {
                return (rejected.reason, true)
            }
            // A tool that requires the device owner asks for Touch ID or the password after the host
            // approves. Accessibility can press the host's button, not the system's prompt.
            let strong = tools.first { $0.name == name }?.approval == .deviceOwner
            var allowed = !Task.isCancelled
            if allowed { allowed = await confirmWrite(action) && !Task.isCancelled }
            if allowed, strong { allowed = await deviceOwner.confirm(Self.ownerReason(action)) && !Task.isCancelled }
            guard allowed else {
                try await runtime.deny(action.id)
                return ("Write denied by host.", true)
            }
            let receipt: Receipt
            let output: String?
            do {
                (receipt, output) = try await runtime.approveReturningOutput(action.id)
            } catch let rejected as InputRejected {
                return ("Approved, but not run: " + rejected.reason, true)
            }
            guard case .success = receipt.outcome, let output else { return ("Write failed.", true) }
            return (output, false)
        } catch {
            for action in runtime.pendingApprovals { _ = try? await runtime.deny(action.id) }
            return ("Write outcome could not be verified.", true)
        }
    }

    /// The text the system prompt shows under the app's name.
    private static func ownerReason(_ approval: Approval) -> String {
        let title = PreviewText.visible(approval.preview.title).prefix(120)
        return "approve \"\(title)\" for an AI client"
    }

    private func success(_ id: JSONValue, _ result: [String: JSONValue]) -> String {
        JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": .object(result)]).jsonString
    }

    private func failure(_ id: JSONValue, _ code: Double, _ message: String, data: JSONValue? = nil) -> String {
        var error: [String: JSONValue] = ["code": .number(code), "message": .string(message)]
        error["data"] = data
        return JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "error": .object(error)]).jsonString
    }
}
