import ErgonVerify
import Foundation

/// MCP 2026-07-28 toward the client. That revision has no handshake: every request carries its
/// protocol version, the client's capabilities and, usually, the client's name in `_meta`, and
/// is served on its own. A request without those fields is 2025-11-25, which starts with
/// `initialize`, and is served as before. One connection may use both, as a client that probes
/// with `server/discover` and then falls back does. Toward the apps the catalog always speaks
/// 2025-11-25.
///
/// What the revision changes here:
/// - The client is named per request, so per-client grants, labels and the exposure mode
///   follow `_meta["io.modelcontextprotocol/clientInfo"].name` of each request.
/// - `tools/list` must not change as a side effect of other requests. A lazy list is therefore
///   always the three catalog tools; `ergon_activate` returns the app's tools with their schemas
///   instead of adding them to the list, and each can be called by name.
/// - `notifications/*/list_changed` go only to an open `subscriptions/listen` stream that asked
///   for them, tagged with its subscription id.
/// - `ping` and `initialize` do not exist; an unknown resource is `-32602`, not `-32002`.
struct ModernRequest: Sendable {
    /// Set while a 2026-07-28 request is served. nil for 2025-11-25.
    @TaskLocal static var current: ModernRequest?
    let clientName: String?
}

/// One open `subscriptions/listen` stream, identified by the id of the request that opened it.
struct Subscription: Sendable {
    let id: JSON
    let tools: Bool
    let resources: Bool
}

extension CatalogServer {
    static let modernVersion = "2026-07-28"
    static let modernVersions = [modernVersion, "2025-11-25"]
    static let versionField = "io.modelcontextprotocol/protocolVersion"
    static let capabilitiesField = "io.modelcontextprotocol/clientCapabilities"
    static let clientInfoField = "io.modelcontextprotocol/clientInfo"
    static let serverInfoField = "io.modelcontextprotocol/serverInfo"
    static let subscriptionField = "io.modelcontextprotocol/subscriptionId"
    static let serverInfo: JSON = ["name": .string(serverName), "version": "0.1.0"]
    /// Results that carry caching hints in 2026-07-28.
    static let cacheable: Set<String> = [
        "server/discover", "tools/list", "prompts/list", "resources/list", "resources/templates/list", "resources/read",
    ]

    /// Picks the revision from the request's `_meta`, checks the fields 2026-07-28 requires,
    /// and gives a modern result the fields that revision requires.
    func modernHandle(_ line: String) async -> String? {
        guard let message = try? JSON.parse(line), let fields = message.objectValue,
            let method = fields["method"]?.stringValue, let id = fields["id"],
            case .object(let meta)? = fields["params"]?["_meta"]
        else { return await respond(line) }
        guard let version = meta[Self.versionField] else {
            // The per-request fields without the one that is required. Other keys under that
            // prefix exist in 2025-11-25 too, so they decide nothing.
            if meta[Self.capabilitiesField] != nil || meta[Self.clientInfoField] != nil {
                return Self.failure(id, -32602, "Missing \(Self.versionField)")
            }
            return await respond(line)
        }
        guard version == .string(Self.modernVersion) else {
            // A modern request in a version this catalog does not speak. A client must not take
            // this for a legacy server, so only a real mismatch gets it.
            return Self.encode([
                "jsonrpc": "2.0", "id": id,
                "error": [
                    "code": -32022, "message": "Unsupported protocol version",
                    "data": ["supported": .array(Self.modernVersions.map(JSON.string)), "requested": version],
                ],
            ])
        }
        guard case .object = meta[Self.capabilitiesField] else {
            return Self.failure(id, -32602, "Missing \(Self.capabilitiesField)")
        }
        var name: String?
        if case .object(let info)? = meta[Self.clientInfoField], let given = info["name"]?.stringValue, !given.isEmpty {
            name = given
        }
        guard let reply = await ModernRequest.$current.withValue(ModernRequest(clientName: name), operation: { await respond(line) })
        else { return nil }
        return Self.modernize(reply, method: method)
    }

    /// Adds `resultType`, the server's name and, for cacheable results, the caching hints.
    /// Turns "resource not found" into `-32602`.
    static func modernize(_ reply: String, method: String) -> String {
        guard case .object(var frame)? = try? JSON.parse(reply) else { return reply }
        if case .object(var result)? = frame["result"] {
            result["resultType"] = "complete"
            var meta = result["_meta"]?.objectValue ?? [:]
            meta[serverInfoField] = serverInfo
            result["_meta"] = .object(meta)
            if cacheable.contains(method) {
                // Grants, the exposure mode and open apps change the answer at any time, and
                // they differ by client: never fresh, never shared.
                result["ttlMs"] = 0
                result["cacheScope"] = "private"
            }
            frame["result"] = .object(result)
        } else if case .object(var error)? = frame["error"], error["code"] == -32002 {
            error["code"] = -32602
            frame["error"] = .object(error)
        }
        return encode(.object(frame))
    }

    /// `subscriptions/listen`: acknowledges the list notifications this catalog sends and keeps
    /// the stream open. The response comes only when the catalog shuts down.
    func listen(id: JSON, params: [String: JSON]) -> String? {
        let filter = params["notifications"]?.objectValue ?? [:]
        let subscription = Subscription(
            id: id, tools: filter["toolsListChanged"] == .bool(true), resources: filter["resourcesListChanged"] == .bool(true))
        subscriptions.removeAll { $0.id == id }
        subscriptions.append(subscription)
        // Only what is honored: no prompts, no per-resource updates.
        var honored: [String: JSON] = [:]
        if subscription.tools { honored["toolsListChanged"] = true }
        if subscription.resources { honored["resourcesListChanged"] = true }
        notify(Self.encode([
            "jsonrpc": "2.0", "method": "notifications/subscriptions/acknowledged",
            "params": ["_meta": [.init(stringLiteral: Self.subscriptionField): id], "notifications": .object(honored)],
        ]))
        return nil
    }

    /// The client cancelled a stream. Nothing is sent back.
    func endSubscription(_ requestID: JSON) {
        subscriptions.removeAll { $0.id == requestID }
    }

    func notifySubscribers(tools: Bool, resources: Bool) {
        for subscription in subscriptions {
            if tools, subscription.tools { notify(Self.listChanged("tools", subscription.id)) }
            if resources, subscription.resources { notify(Self.listChanged("resources", subscription.id)) }
        }
    }

    static func listChanged(_ kind: String, _ subscription: JSON) -> String {
        encode([
            "jsonrpc": "2.0", "method": .string("notifications/\(kind)/list_changed"),
            "params": ["_meta": [.init(stringLiteral: subscriptionField): subscription]],
        ])
    }

    /// Ends every open stream with its completion result, as a server that shuts down should.
    func closeSubscriptions() {
        for subscription in subscriptions {
            notify(Self.encode([
                "jsonrpc": "2.0", "id": subscription.id,
                "result": [
                    "resultType": "complete",
                    "_meta": [.init(stringLiteral: Self.subscriptionField): subscription.id, .init(stringLiteral: Self.serverInfoField): Self.serverInfo],
                ],
            ]))
        }
        subscriptions = []
    }
}
