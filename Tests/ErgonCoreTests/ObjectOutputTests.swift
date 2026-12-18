import AppIntents
import ErgonCore
import ErgonMCP
import Foundation
import Testing

private struct Source: ActionOutputObject {
    let app: String
    let bundle: String?
    static let actionOutputFields: [OutputField] = [.required("app", String.self), .optional("bundle", String.self)]
}

private struct Clip: ActionOutputObject {
    let text: String
    let pinned: Bool
    let uses: Int
    let tags: [String]
    let note: String?
    let source: Source
    static let actionOutputFields: [OutputField] = [
        .required("text", String.self), .required("pinned", Bool.self), .required("uses", Int.self),
        .required("tags", [String].self), .optional("note", String.self), .required("source", Source.self),
    ]
}

/// Declares a field it never encodes, so every result breaks its own schema.
private struct Liar: ActionOutputObject {
    let text: String
    static let actionOutputFields: [OutputField] = [.required("text", String.self), .required("count", Int.self)]
}

private struct Nest<Inner: ActionOutputObject>: ActionOutputObject {
    let inner: Inner
    static var actionOutputFields: [OutputField] { [.required("inner", Inner.self)] }
}

/// Seven objects deep, one more than the server publishes.
private struct Deep: ActionOutputObject {
    let clip: Nest<Nest<Nest<Nest<Clip>>>>
    static let actionOutputFields: [OutputField] = [.required("clip", Nest<Nest<Nest<Nest<Clip>>>>.self)]
}

// An app's own entity. Ergon never conforms it to ActionOutput.
private struct HistoryItem: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "History Item"
    static let defaultQuery = Query()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    struct Query: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [HistoryItem] { [] }
    }
}

private struct Latest: AppIntent {
    static let title: LocalizedStringResource = "Latest Item"
    func perform() async throws -> some IntentResult & ReturnsValue<HistoryItem> {
        .result(value: HistoryItem(id: "1", title: "Hello"))
    }
}

private struct Find: AppIntent {
    static let title: LocalizedStringResource = "Find Item"
    @Parameter(title: "Query") var query: String
    func perform() async throws -> some IntentResult & ReturnsValue<HistoryItem> {
        .result(value: HistoryItem(id: query, title: query.uppercased()))
    }
}

private struct Pin: AppIntent {
    static let title: LocalizedStringResource = "Pin Item"
    @Parameter(title: "Identifier") var identifier: String
    func perform() async throws -> some IntentResult & ReturnsValue<HistoryItem> {
        .result(value: HistoryItem(id: identifier, title: "Pinned"))
    }
}

@MainActor
struct ObjectOutputTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-objects-\(UUID())")
    private let meta =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func result(_ server: MCPServer, _ name: String, _ arguments: String = "{}") async throws
        -> [String: JSONValue]
    {
        let line =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),"name":"\#(name)","arguments":\#(arguments)}}"#
        let reply = try #require(await server.handle(line))
        guard case .object(let body)? = JSONValue(jsonString: reply), case .object(let result)? = body["result"] else {
            Issue.record("Unexpected reply \(reply)")
            return [:]
        }
        return result
    }

    private func tools(_ server: MCPServer) async throws -> [String: JSONValue] {
        let reply = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(meta)}}"#))
        guard case .object(let body)? = JSONValue(jsonString: reply), case .object(let result)? = body["result"],
            case .array(let tools)? = result["tools"]
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: tools.compactMap { tool in
            guard case .object(let fields) = tool, let name = fields["name"]?.stringValue else { return nil }
            return (name, tool)
        })
    }

    @Test func objectSchemasUseRequiredAndNullableTypes() {
        guard case .object(let schema) = Clip.actionOutputSchema, case .object(let properties)? = schema["properties"]
        else {
            Issue.record("Expected an object schema")
            return
        }
        #expect(schema["type"] == .string("object") && schema["additionalProperties"] == .bool(false))
        #expect(
            schema["required"]
                == .array(["text", "pinned", "uses", "tags", "source"].map(JSONValue.string)))
        #expect(properties["note"] == .object(["type": .array([.string("string"), .string("null")])]))
        #expect(properties["tags"] == .object(["type": .string("array"), "items": .object(["type": .string("string")])]))
        #expect(properties["source"] == Source.actionOutputSchema)
    }

    @Test func objectResultsArePublishedAndCheckedBeforeTheyLeave() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = Clip(
            text: "hi", pinned: true, uses: 3, tags: ["a"], note: nil, source: Source(app: "Notes", bundle: nil))
        let actions: [DynamicTool] = [
            .read("clip", description: "Clip") { clip },
            .read("liar", description: "Breaks its schema") { Liar(text: "x") },
            .read("deep", description: "Too deep to publish") { Deep(clip: Nest(inner: Nest(inner: Nest(inner: Nest(inner: clip))))) },
        ]
        let server = try MCPServer(
            actions: actions, exposing: ["clip", "liar", "deep"], receiptsURL: directory.appending(path: "log.jsonl"))
        let listed = try await tools(server)
        guard case .object(let clipTool)? = listed["clip"], case .object(let deepTool)? = listed["deep"] else {
            Issue.record("Missing tools")
            return
        }
        #expect(
            clipTool["outputSchema"]
                == .object([
                    "type": .string("object"), "additionalProperties": .bool(false),
                    "required": .array([.string("value")]), "properties": .object(["value": Clip.actionOutputSchema]),
                ]))
        #expect(deepTool["outputSchema"] == nil)

        let value = try await result(server, "clip")
        #expect(
            value["structuredContent"]
                == .object([
                    "value": .object([
                        "text": .string("hi"), "pinned": .bool(true), "uses": .number(3), "tags": .array([.string("a")]),
                        "source": .object(["app": .string("Notes")]),
                    ])
                ]))
        let broken = try await result(server, "liar")
        #expect(broken["isError"] == .bool(true) && broken["structuredContent"] == nil)
        let deep = try await result(server, "deep")
        #expect(deep["isError"] == nil && deep["structuredContent"] == nil)
    }

    @Test func appIntentsReturningEntitiesAreMappedWithoutConformingThem() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let latest = try AppIntentAdapter.read(
            Latest.self, name: "latest", description: "Latest item", authorize: { true },
            map: { Source(app: $0.title, bundle: $0.id) })
        let find = try AppIntentAdapter.read(
            Find.self, name: "find", description: "Find item", argument: "query",
            authorize: { (query: String) in query != "blocked" }, bind: { $0.query = $1 }, map: { $0.title })
        let pinned = PinLog()
        let pin = try AppIntentAdapter.approvalRequired(
            Pin.self, name: "pin", description: "Pin item", argument: "identifier",
            preview: { ActionPreview(title: "Pin", detail: $0) }, authorize: { _ in true },
            bind: { $0.identifier = $1 },
            summary: { item in
                pinned.record(item.id)
                return "Pinned \(item.id)"
            })
        let server = try MCPServer(
            actions: [latest, find, pin], exposing: ["latest", "find"], allowingWrites: ["pin"],
            receiptsURL: directory.appending(path: "log.jsonl")
        ) { _ in true }

        let value = try await result(server, "latest")
        #expect(value["structuredContent"] == .object(["value": .object(["app": .string("Hello"), "bundle": .string("1")])]))
        let found = try await result(server, "find", #"{"query":"abc"}"#)
        #expect(found["structuredContent"] == .object(["value": .string("ABC")]))
        let blocked = try await result(server, "find", #"{"query":"blocked"}"#)
        #expect(blocked["isError"] == .bool(true))
        let wrote = try await result(server, "pin", #"{"identifier":"7"}"#)
        #expect(wrote["isError"] == nil && pinned.ids == ["7"])
    }
}

private final class PinLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var ids: [String] { lock.withLock { stored } }
    func record(_ id: String) { lock.withLock { stored.append(id) } }
}
