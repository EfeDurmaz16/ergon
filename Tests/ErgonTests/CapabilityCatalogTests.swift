import Ergon
import ErgonTools
import Foundation
import Testing

struct CapabilityCatalogTests {
    @available(macOS 26.0, iOS 26.1, *)
    private func dynamic(_ name: String, arguments: [SchemaProperty] = []) -> DynamicTool {
        DynamicTool(
            name: name, description: "Read a fixture", arguments: arguments, effect: .read,
            run: { _ in
                Issue.record("Discovery must not call tools")
                return ""
            })
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func reflectsGatesAndHostMetadataWithoutCallingTools() throws {
        let read = SpyReadTool()
        let undoable = SpyReversibleTool()
        let set = Toolset(
            name: "sample", description: "Fixtures",
            tools: [read, undoable, SpyBothTool(), UnclassifiedTool()],
            dynamicTools: [dynamic("search")])
        let catalog = try CapabilityCatalog(
            toolsets: [set],
            metadata: ["search": .init(availability: .unavailable, permissions: ["example.read"])])
        #expect(catalog.capabilities.map(\.effect) == [.read, .reversible, .approval, .approval, .read])
        #expect(catalog["search"]?.permissions == ["example.read"])
        #expect(catalog["search"]?.availability == .unavailable)
        #expect(catalog[read.name]?.availability == .unknown)
        #expect(catalog["missing"] == nil)
        #expect(read.executions.withLock { $0 } == 0)
        #expect(undoable.executionCount == 0)
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func catalogMatchesBackendSchemasIncludingBundledServices() throws {
        let entries = try CapabilityCatalog(toolsets: ErgonToolkit.allToolsets()).capabilities
        let data = try JSONEncoder().encode(entries)
        #expect(try JSONDecoder().decode([Capability].self, from: data) == entries)
        let calendar = try #require(entries.first { $0.name == "createCalendarEvent" })
        let expected = try JSONEncoder().encode(CalendarCreateTool().parameters)
        #expect(calendar.inputSchema == JSONValue(jsonString: String(decoding: expected, as: UTF8.self)))
        let github = try #require(entries.first { $0.name == "searchRepositories" })
        #expect(github.domain == "github")
        #expect(ToolArguments(jsonString: github.inputSchema.jsonString)["required"] == .array([.string("query")]))
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func ambiguousNamesAndStaleMetadataAreRejected() {
        let first = Toolset(name: "one", description: "", tools: [SpyReadTool()])
        let second = Toolset(name: "two", description: "", dynamicTools: [dynamic("spyRead")])
        #expect(throws: CapabilityCatalog.CatalogError.duplicateTool("spyRead")) {
            try CapabilityCatalog(toolsets: [first, second])
        }
        #expect(throws: CapabilityCatalog.CatalogError.duplicateDomain("one")) {
            try CapabilityCatalog(toolsets: [first, first])
        }
        #expect(throws: CapabilityCatalog.CatalogError.unknownTool("typo")) {
            try CapabilityCatalog(toolsets: [first], metadata: ["typo": .init()])
        }
    }

    @Test(arguments: [
        ErgonSchema.integer(minimum: 2, maximum: 1), .integer(minimum: 1, maximum: nil),
        .number(minimum: nil, maximum: 2.5),
    ])
    @available(macOS 26.0, iOS 26.1, *)
    func rejectsInvalidNestedRangesBeforeSchemaGeneration(range: ErgonSchema) {
        let field = SchemaProperty(name: "items", description: "", schema: .array(of: range))
        let set = Toolset(name: "one", description: "", dynamicTools: [dynamic("bad", arguments: [field])])
        #expect(throws: CapabilityCatalog.CatalogError.invalidSchema("bad")) {
            try CapabilityCatalog(toolsets: [set])
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func refusesDuplicatePropertiesAndBlankToolNames() {
        let field = SchemaProperty(name: "id", description: "", schema: .string(oneOf: []))
        let duplicate = dynamic("ambiguous", arguments: [field, field])
        #expect(throws: CapabilityCatalog.CatalogError.invalidSchema("ambiguous")) {
            try CapabilityCatalog(toolsets: [Toolset(name: "one", description: "", dynamicTools: [duplicate])])
        }
        let blank = dynamic(" ")
        #expect(throws: CapabilityCatalog.CatalogError.invalidName(" ")) {
            try CapabilityCatalog(toolsets: [Toolset(name: "one", description: "", dynamicTools: [blank])])
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func selectionNeverFallsBackToTheFullSet() throws {
        let set = Toolset(
            name: "one", description: "Fixtures", tools: [SpyReadTool(), SpyConsequentialTool()],
            dynamicTools: [dynamic("search")], instructions: "Use the fixtures.")
        #expect(set.selecting(["typo"]) == nil)
        let selected = try #require(set.selecting(["spyRead", "search"]))
        #expect(selected.tools.map(\.name) == ["spyRead"])
        #expect(selected.dynamicTools.map(\.name) == ["search"])
        #expect(selected.instructions == set.instructions)
    }
}
