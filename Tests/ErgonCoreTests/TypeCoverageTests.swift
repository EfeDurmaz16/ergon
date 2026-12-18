import AppIntents
import ErgonMCP
import Foundation
import Testing

/// Values a model can send for each input type, and whether the type takes them.
private struct Sample: Sendable {
    let label: String
    let arguments: String
    let accepted: Bool
}

private struct Entry: Codable, Sendable, Equatable {
    struct Tag: Codable, Sendable, Equatable {
        var name: String
        var weight: Double?
    }

    var project: String
    var minutes: Int
    var start: Date
    var link: URL?
    var id: UUID
    var mode: String
    var tags: [Tag]
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func record(_ name: String) { lock.withLock { names.append(name) } }
    var all: [String] { lock.withLock { names } }
}

private let entrySchema: [SchemaProperty] = [
    .input("project", String.self), .input("minutes", Int.self), .input("start", Date.self),
    .input("link", URL.self, optional: true), .input("id", UUID.self), .choice("mode", ["billable", "internal"]),
    .objects("tags", type: "Entry.Tag", [.input("name", String.self), .input("weight", Double.self, optional: true)]),
]

private let goodEntry = #"{"project":"Acme","minutes":30,"start":"2026-12-18T09:30:00Z","id":"123E4567-E89B-12D3-A456-426614174000","mode":"billable","tags":[{"name":"a","weight":1.5},{"name":"b"}]}"#

@MainActor
struct TypeCoverageTests {
    /// Each tool decodes its arguments first, as a generated binding does, then records the call.
    private func tools(_ calls: Calls) -> [DynamicTool] {
        [
            DynamicTool.read("date", description: "d", inputs: [.input("at", Date.self)]) { inputs in
                let at: Date = try inputs.required("at")
                calls.record("date")
                return at
            },
            DynamicTool.read("url", description: "u", inputs: [.input("to", URL.self)]) { inputs in
                let to: URL = try inputs.required("to")
                calls.record("url")
                return to.isFileURL ? "file:" + to.path : to.absoluteString
            },
            DynamicTool.read("uuid", description: "u", inputs: [.input("id", UUID.self)]) { inputs in
                let id: UUID = try inputs.required("id")
                calls.record("uuid")
                return id
            },
            DynamicTool.read("dates", description: "d", inputs: [.input("days", [Date].self, optional: true)]) { inputs in
                let days: [Date]? = try inputs.optional("days")
                calls.record("dates")
                return days?.count ?? -1
            },
            DynamicTool.read("entry", description: "e", inputs: [.object("entry", type: "Entry", entrySchema)]) { inputs in
                let entry: Entry = try inputs.decoded("entry")
                calls.record("entry")
                return "\(entry.project) \(entry.minutes) \(ActionValue.text(entry.start)) \(entry.tags.count) \(entry.link?.path ?? "-")"
            },
            DynamicTool.read(
                "entries", description: "e",
                inputs: [.objects("entries", type: "Entry", entrySchema, optional: true, limits: InputLimits(maxItems: 2))]
            ) { inputs in
                let entries: [Entry]? = try inputs.decodedIfPresent("entries")
                calls.record("entries")
                return entries?.count ?? -1
            },
        ]
    }

    private let samples: [String: [Sample]] = [
        "date": [
            Sample(label: "utc", arguments: #"{"at":"2026-12-18T09:30:00Z"}"#, accepted: true),
            Sample(label: "offset", arguments: #"{"at":"2026-12-18T12:30:00+03:00"}"#, accepted: true),
            Sample(label: "fraction", arguments: #"{"at":"2026-12-18T09:30:00.250Z"}"#, accepted: true),
            Sample(label: "date only", arguments: #"{"at":"2026-12-18"}"#, accepted: false),
            Sample(label: "no zone", arguments: #"{"at":"2026-12-18T09:30:00"}"#, accepted: false),
            Sample(label: "words", arguments: #"{"at":"tomorrow"}"#, accepted: false),
            Sample(label: "number", arguments: #"{"at":788000000}"#, accepted: false),
            Sample(label: "missing", arguments: "{}", accepted: false),
        ],
        "url": [
            Sample(label: "https", arguments: #"{"to":"https://example.com/a?b=1"}"#, accepted: true),
            Sample(label: "file url", arguments: #"{"to":"file:///tmp/a.txt"}"#, accepted: true),
            Sample(label: "path", arguments: #"{"to":"/tmp/a b.txt"}"#, accepted: true),
            Sample(label: "relative", arguments: #"{"to":"notes/a.txt"}"#, accepted: false),
            Sample(label: "empty", arguments: #"{"to":""}"#, accepted: false),
            Sample(label: "padded", arguments: #"{"to":" https://example.com"}"#, accepted: false),
            Sample(label: "number", arguments: #"{"to":1}"#, accepted: false),
        ],
        "uuid": [
            Sample(label: "upper", arguments: #"{"id":"123E4567-E89B-12D3-A456-426614174000"}"#, accepted: true),
            Sample(label: "lower", arguments: #"{"id":"123e4567-e89b-12d3-a456-426614174000"}"#, accepted: true),
            Sample(label: "short", arguments: #"{"id":"123E4567"}"#, accepted: false),
            Sample(label: "number", arguments: #"{"id":7}"#, accepted: false),
        ],
        "dates": [
            Sample(label: "absent", arguments: "{}", accepted: true),
            Sample(label: "two", arguments: #"{"days":["2026-12-18T09:30:00Z","2026-12-19T09:30:00Z"]}"#, accepted: true),
            Sample(label: "one bad", arguments: #"{"days":["2026-12-18T09:30:00Z","soon"]}"#, accepted: false),
            Sample(label: "not a list", arguments: #"{"days":"2026-12-18T09:30:00Z"}"#, accepted: false),
        ],
        "entry": [
            Sample(label: "whole", arguments: #"{"entry":\#(goodEntry)}"#, accepted: true),
            Sample(
                label: "with link",
                arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #""minutes":30"#, with: #""minutes":30,"link":"/tmp/a.txt""#))}"#,
                accepted: true),
            Sample(label: "missing field", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #""project":"Acme","#, with: ""))}"#, accepted: false),
            Sample(label: "extra field", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #""minutes":30"#, with: #""minutes":30,"rate":1"#))}"#, accepted: false),
            Sample(label: "bad date", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: "2026-12-18T09:30:00Z", with: "yesterday"))}"#, accepted: false),
            Sample(label: "bad enum", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: "billable", with: "free"))}"#, accepted: false),
            Sample(label: "fraction for Int", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #""minutes":30"#, with: #""minutes":30.5"#))}"#, accepted: false),
            Sample(label: "bad nested", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #"{"name":"b"}"#, with: #"{"weight":2}"#))}"#, accepted: false),
            Sample(label: "nested extra", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #"{"name":"b"}"#, with: #"{"name":"b","x":1}"#))}"#, accepted: false),
            Sample(label: "null optional", arguments: #"{"entry":\#(goodEntry.replacingOccurrences(of: #""minutes":30"#, with: #""minutes":30,"link":null"#))}"#, accepted: false),
            Sample(label: "not an object", arguments: #"{"entry":"Acme"}"#, accepted: false),
        ],
        "entries": [
            Sample(label: "absent", arguments: "{}", accepted: true),
            Sample(label: "two", arguments: #"{"entries":[\#(goodEntry),\#(goodEntry)]}"#, accepted: true),
            Sample(label: "three", arguments: #"{"entries":[\#(goodEntry),\#(goodEntry),\#(goodEntry)]}"#, accepted: false),
            Sample(label: "one bad", arguments: #"{"entries":[\#(goodEntry),{"project":"x"}]}"#, accepted: false),
        ],
    ]

    /// The pin: for every type, the document a client is shown and the check the binding makes
    /// accept and refuse the same values, on the MCP path and on a direct call, and a refused
    /// value never reaches the function.
    @Test func publishedSchemaAndEnforcedCheckAgreeForEveryType() async throws {
        let directCalls = Calls()
        let serverCalls = Calls()
        let log = URL.temporaryDirectory.appending(path: "ergon-types-\(UUID()).jsonl")
        let serverLog = URL.temporaryDirectory.appending(path: "ergon-types-\(UUID()).jsonl")
        defer {
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: serverLog)
        }
        let runtime = try ActionRuntime(actions: tools(directCalls), receiptsURL: log)
        let names = Set(samples.keys)
        let server = try MCPServer(actions: tools(serverCalls), exposing: names, receiptsURL: serverLog)
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        let described = try ActionRuntime.describe(tools(Calls()))
        for (name, cases) in samples.sorted(by: { $0.key < $1.key }) {
            let schema = try #require(described.first { $0.name == name }).inputSchema
            #expect(InputValidation.supports(schema), "\(name)")
            for sample in cases {
                guard case .object(let arguments)? = JSONValue(jsonString: sample.arguments) else {
                    Issue.record("\(name) \(sample.label): bad sample")
                    continue
                }
                let document = InputValidation.violation(arguments, schema: schema) == nil
                #expect(document == sample.accepted, "\(name) \(sample.label): published schema")

                let before = directCalls.all.count
                let direct = (try? await runtime.invoke(named: name, argumentsJSON: sample.arguments)) != nil
                #expect(direct == sample.accepted, "\(name) \(sample.label): direct call")
                #expect((directCalls.all.count > before) == sample.accepted, "\(name) \(sample.label): function reached")

                let served = serverCalls.all.count
                let line = await server.handle(
                    #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(sample.arguments)}}"#)
                guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)),
                    case .object(let result)? = response["result"]
                else {
                    Issue.record("\(name) \(sample.label): no result")
                    continue
                }
                #expect((result["isError"] != .bool(true)) == sample.accepted, "\(name) \(sample.label): MCP call")
                #expect((serverCalls.all.count > served) == sample.accepted, "\(name) \(sample.label): served function reached")
            }
        }
    }

    @Test func valuesArriveTypedAndResultsUseTheSameText() async throws {
        let log = URL.temporaryDirectory.appending(path: "ergon-types-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: log) }
        let runtime = try ActionRuntime(actions: tools(Calls()), receiptsURL: log)
        #expect(try await runtime.invoke(named: "date", argumentsJSON: #"{"at":"2026-12-18T12:30:00+03:00"}"#) == "2026-12-18T09:30:00Z")
        #expect(try await runtime.invoke(named: "date", argumentsJSON: #"{"at":"2026-12-18T09:30:00.250Z"}"#) == "2026-12-18T09:30:00.250Z")
        #expect(try await runtime.invoke(named: "url", argumentsJSON: #"{"to":"/tmp/a b.txt"}"#) == "file:/tmp/a b.txt")
        #expect(try await runtime.invoke(named: "url", argumentsJSON: #"{"to":"https://example.com/a?b=1"}"#) == "https://example.com/a?b=1")
        #expect(try await runtime.invoke(named: "uuid", argumentsJSON: #"{"id":"123e4567-e89b-12d3-a456-426614174000"}"#) == "123E4567-E89B-12D3-A456-426614174000")
        let withLink = goodEntry.replacingOccurrences(of: #""minutes":30"#, with: #""minutes":30,"link":"/tmp/a.txt""#)
        #expect(try await runtime.invoke(named: "entry", argumentsJSON: #"{"entry":\#(withLink)}"#) == "Acme 30 2026-12-18T09:30:00Z 2 /tmp/a.txt")
    }

    @Test func nestedObjectsArePublishedOnceUnderTheirName() throws {
        let described = try ActionRuntime.describe(tools(Calls()))
        guard case .object(let root) = try #require(described.first { $0.name == "entry" }).inputSchema,
            case .object(let definitions)? = root["$defs"], case .object(let properties)? = root["properties"],
            case .object(let entry)? = definitions["Entry"], case .object(let fields)? = entry["properties"]
        else {
            Issue.record("unexpected schema shape")
            return
        }
        #expect(Set(definitions.keys) == ["Entry", "Entry.Tag"])
        #expect(properties["entry"] == .object(["$ref": .string("#/$defs/Entry"), "description": .string("entry")]))
        #expect(fields["start"] == .object(["type": .string("string"), "format": .string("date-time"), "description": .string("start")]))
        #expect(fields["link"] == .object(["type": .string("string"), "format": .string("uri-reference"), "description": .string("link")]))
        #expect(fields["id"] == .object(["type": .string("string"), "format": .string("uuid"), "description": .string("id")]))
        #expect(entry["required"] == .array(["project", "minutes", "start", "id", "mode", "tags"].map(JSONValue.string)))
        #expect(entry["additionalProperties"] == .bool(false))
    }

    @Test func twoShapesUnderOneNameAreRefused() {
        let tool = DynamicTool.read(
            "clash", description: "c",
            inputs: [.object("a", type: "Item", [.input("x", String.self)]), .object("b", type: "Item", [.input("y", Int.self)])]
        ) { _ in "x" }
        #expect(throws: ActionRuntime.ConfigurationError.invalidSchema("clash")) { try ActionRuntime.describe([tool]) }
        let same = DynamicTool.read(
            "same", description: "s",
            inputs: [.object("a", type: "Item", [.input("x", String.self)]), .object("b", type: "Item", [.input("x", String.self)])]
        ) { _ in "x" }
        #expect(throws: Never.self) { try ActionRuntime.describe([same]) }
    }

    @Test func aFormatTheCheckerDoesNotKnowIsNeverPublished() {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["mail": .object(["type": .string("string"), "format": .string("email")])]),
        ])
        #expect(!InputValidation.supports(schema))
        let twoRules: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["at": .object(["type": .string("string"), "format": .string("date-time"), "maxLength": .number(5)])]),
        ])
        #expect(!InputValidation.supports(twoRules))
        let dangling: JSONValue = .object([
            "type": .string("object"), "properties": .object(["x": .object(["$ref": .string("#/$defs/Missing")])]),
        ])
        #expect(!InputValidation.supports(dangling))
        let loop: JSONValue = .object([
            "type": .string("object"), "properties": .object(["x": .object(["$ref": .string("#/$defs/Node")])]),
            "$defs": .object(["Node": .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object(["next": .object(["$ref": .string("#/$defs/Node")])]),
            ])]),
        ])
        #expect(!InputValidation.supports(loop))
    }

    @Test func aTypeThatDecodesDifferentlyIsRefusedWithoutItsValues() async throws {
        struct Renamed: Decodable, Sendable {
            var title: String
            enum CodingKeys: String, CodingKey { case title = "name" }
        }
        let tool = DynamicTool.read("renamed", description: "r", inputs: [.object("item", type: "Renamed", [.input("title", String.self)])]) { inputs in
            let item: Renamed = try inputs.decoded("item")
            return item.title
        }
        let log = URL.temporaryDirectory.appending(path: "ergon-types-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: log) }
        let runtime = try ActionRuntime(actions: [tool], receiptsURL: log)
        await #expect(throws: InputRejected("item could not be read: missing name.")) {
            try await runtime.invoke(named: "renamed", argumentsJSON: #"{"item":{"title":"secret text"}}"#)
        }
    }
}

// MARK: - App Entities

private struct ClipEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Clip"
    static let defaultQuery = ClipQuery()
    var id: UUID
    var text: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(text)") }
}

private struct ClipQuery: EntityQuery {
    static let known = [
        ClipEntity(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, text: "first"),
        ClipEntity(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, text: "second"),
    ]
    func entities(for identifiers: [UUID]) async throws -> [ClipEntity] {
        // Returned out of order on purpose: the caller must not rely on the query's order.
        Self.known.reversed().filter { identifiers.contains($0.id) }
    }
}

struct EntityLookupTests {
    @Test func anEntityIsFoundByTheTextOfItsIdentifier() async throws {
        let first = try await AppIntentAdapter.entity(ClipEntity.self, id: "00000000-0000-0000-0000-000000000001", argument: "clip")
        #expect(first.text == "first")
        #expect(AppIntentAdapter.identifier(of: first) == "00000000-0000-0000-0000-000000000001")
        let both = try await AppIntentAdapter.entities(
            ClipEntity.self, ids: ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"], argument: "clips")
        #expect(both.map(\.text) == ["first", "second"])
    }

    @Test func anUnknownOrMalformedIdentifierIsRefusedByName() async {
        await #expect(throws: InputRejected("No clip has the id 00000000-0000-0000-0000-000000000009.")) {
            _ = try await AppIntentAdapter.entity(ClipEntity.self, id: "00000000-0000-0000-0000-000000000009", argument: "clip")
        }
        await #expect(throws: InputRejected("clip is not a valid id: nine.")) {
            _ = try await AppIntentAdapter.entity(ClipEntity.self, id: "nine", argument: "clip")
        }
        await #expect(throws: InputRejected("No clips has the id 00000000-0000-0000-0000-000000000009.")) {
            _ = try await AppIntentAdapter.entities(
                ClipEntity.self, ids: ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000009"], argument: "clips")
        }
    }
}
