import ErgonVerify
import Foundation

/// Lazy exposure: with many apps, listing every tool floods a client. In lazy mode `tools/list`
/// holds `ergon_apps`, `ergon_search` and `ergon_activate`, plus the tools of the apps this
/// session activated. Search reads the registered names and descriptions, so it starts no app.
/// Grants and effects decide exactly as in eager mode: lazy mode only lists less. A granted tool
/// called by name works without activating first, and activates its app.
extension CatalogServer {
    public static let searchTool = "ergon_search"
    public static let activateTool = "ergon_activate"
    static let searchLimit = 50

    /// `--lazy`/`--eager` on `ergon catalog mcp`, else `exposure` in allowed.json for this
    /// client, else eager.
    func exposure() -> Exposure {
        if let forcedExposure { return forcedExposure }
        return (try? store.allowList().exposure(for: clientName)) ?? .eager
    }

    /// Adds apps to the active set. Sends `tools/list_changed` when the set grew.
    func activateApps(_ ids: [String]) {
        // 2026-07-28 requests keep no state: the list does not grow, see Modern.swift.
        guard ModernRequest.current == nil else { return }
        let new = ids.filter { !active.contains($0) }
        guard !new.isEmpty else { return }
        active += new
        if initialized { notify(Self.encode(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])) }
    }

    /// Lowercased words of a name or text, with camelCase and snake_case split: `logMinutes`
    /// gives `log` and `minutes`.
    public static func words(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character.isLetter || character.isNumber {
                if character.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                    out.append(current)
                    current = ""
                }
                current.append(character)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
            previous = character
        }
        if !current.isEmpty { out.append(current) }
        return out.map { $0.lowercased() }.filter { !$0.isEmpty }
    }

    func search(_ id: JSON, _ arguments: JSON?) -> String {
        guard let query = arguments?["query"]?.stringValue, !Self.words(query).isEmpty else {
            return Self.failure(id, -32602, "ergon_search needs a query: what the user wants to do, in a few words.")
        }
        var limit = 10
        if case .integer(let value)? = arguments?["limit"] { limit = Int(max(1, min(Int64(Self.searchLimit), value))) }
        let apps: [AllowedApp]
        do { apps = try allowedAppsOrError() } catch {
            return Self.toolError(id, Self.allowlistText(error), code: ErrorCode.allowlistUnreadable)
        }
        let entries = Dictionary(store.entries().apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let wanted = Set(Self.words(query))
        var hits: [(score: Int, app: AllowedApp, tool: String, effect: Effect, description: String)] = []
        for app in apps where FileManager.default.isExecutableFile(atPath: app.command[0]) {
            let appWords = Set(Self.words(app.name) + Self.words(app.id))
            for (tool, effect) in app.tools {
                let description = entries[app.id]?.tools.first { $0.name == tool }?.description ?? ""
                let toolWords = Set(Self.words(tool) + Self.words(description))
                // A word counts when a name or description word starts with it, so `invoice` finds `invoiceTotal`.
                let score = wanted.reduce(0) { total, word in
                    let inTool = toolWords.contains { $0.hasPrefix(word) }
                    let inApp = appWords.contains { $0.hasPrefix(word) }
                    return total + (inTool ? 2 : 0) + (inApp ? 1 : 0)
                }
                if score > 0 { hits.append((score, app, tool, effect, description)) }
            }
        }
        hits.sort { ($0.score, $1.app.id, $1.tool) > ($1.score, $0.app.id, $0.tool) }
        // 2026-07-28 keeps no active set, so `active` is left out there.
        let stateful = ModernRequest.current == nil
        let value = JSON.array(hits.prefix(limit).compactMap { hit -> JSON? in
            guard let exposed = CatalogName.compose(app: hit.app.id, tool: hit.tool) else { return nil }
            var fields: [String: JSON] = [
                "app": .string(hit.app.id), "appName": .string(hit.app.name), "tool": .string(exposed),
                "effect": .string(hit.effect.rawValue), "description": .string(hit.description),
            ]
            if stateful { fields["active"] = .bool(active.contains(hit.app.id)) }
            return .object(fields)
        })
        return Self.success(id, [
            "structuredContent": ["value": value],
            "content": [["type": "text", "text": .string(value.compactText)]],
        ])
    }

    func activate(_ id: JSON, _ arguments: JSON?) async -> String {
        guard let requested = arguments?["apps"]?.arrayValue?.compactMap(\.stringValue), !requested.isEmpty else {
            return Self.failure(id, -32602, "ergon_activate needs apps: a list of app ids from ergon_apps or ergon_search.")
        }
        let apps: [AllowedApp]
        do { apps = try allowedAppsOrError() } catch {
            return Self.toolError(id, Self.allowlistText(error), code: ErrorCode.allowlistUnreadable)
        }
        let allowed = Set(apps.map(\.id))
        let unknown = requested.filter { !allowed.contains($0) }
        guard unknown.isEmpty else {
            return Self.toolError(
                id, "Not an app this client may use: \(unknown.joined(separator: ", ")). `ergon_apps` lists them.",
                code: ErrorCode.unknownApp)
        }
        activateApps(requested)
        let tools = apps.filter { requested.contains($0.id) }.flatMap { app in
            app.tools.keys.sorted().compactMap { CatalogName.compose(app: app.id, tool: $0) }
        }
        var fields: [String: JSON] = ["active": .array(active.map(JSON.string)), "tools": .array(tools.map(JSON.string))]
        if ModernRequest.current != nil {
            // No active set on 2026-07-28. The tools come back here instead, with their schemas,
            // and each can be called by name.
            fields["active"] = []
            var listed: [JSON] = []
            for app in apps where requested.contains(app.id) { listed += await descriptors(of: app) }
            fields["descriptors"] = .array(listed)
        }
        let value = JSON.object(fields)
        return Self.success(id, [
            "structuredContent": ["value": value],
            "content": [["type": "text", "text": .string(value.compactText)]],
        ])
    }

    static let searchDescriptor: JSON = [
        "name": .string(searchTool),
        "description": """
            Find the actions of the Mac apps this client may use, by what the user wants to do. Matches words \
            against app names, action names and descriptions. Returns each match's tool name, app, whether it \
            reads or writes, and whether its app is active. Call ergon_activate with the app ids to list their \
            tools, or call a returned tool by name. Starts no app.
            """,
        "inputSchema": [
            "type": "object", "required": ["query"], "additionalProperties": false,
            "properties": [
                "query": ["type": "string", "description": "What the user wants to do, in a few words."],
                "limit": ["type": "integer", "minimum": 1, "maximum": .integer(Int64(searchLimit))],
            ],
        ],
        "annotations": ["readOnlyHint": true],
        "outputSchema": [
            "type": "object", "required": ["value"], "additionalProperties": false,
            "properties": [
                "value": [
                    "type": "array",
                    "items": [
                        "type": "object", "additionalProperties": false,
                        "required": ["app", "appName", "tool", "effect", "description"],
                        "properties": [
                            "app": ["type": "string"], "appName": ["type": "string"], "tool": ["type": "string"],
                            "effect": ["type": "string", "enum": ["read", "write"]], "description": ["type": "string"],
                            "active": ["type": "boolean"],
                        ],
                    ],
                ]
            ],
        ],
    ]

    static let activateDescriptor: JSON = [
        "name": .string(activateTool),
        "description": """
            List the tools of these apps in this session. Their tools appear after the next tools/list; \
            the catalog sends notifications/tools/list_changed. Changes nothing in any app and starts no app.
            """,
        "inputSchema": [
            "type": "object", "required": ["apps"], "additionalProperties": false,
            "properties": ["apps": ["type": "array", "items": ["type": "string"], "minItems": 1]],
        ],
        "annotations": ["readOnlyHint": true],
        "outputSchema": [
            "type": "object", "required": ["value"], "additionalProperties": false,
            "properties": [
                "value": [
                    "type": "object", "required": ["active", "tools"], "additionalProperties": false,
                    "properties": [
                        "active": ["type": "array", "items": ["type": "string"]],
                        "tools": ["type": "array", "items": ["type": "string"]],
                        "descriptors": ["type": "array", "items": ["type": "object"]],
                    ],
                ]
            ],
        ],
    ]
}
