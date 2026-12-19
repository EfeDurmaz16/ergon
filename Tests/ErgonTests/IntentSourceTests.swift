import Ergon
import Testing

struct IntentSourceTests {
    @available(macOS 26.0, iOS 26.1, *)
    private func catalog(_ tools: [DynamicTool]) throws -> CapabilityCatalog {
        try CapabilityCatalog(toolsets: [Toolset(name: "editor", description: "", dynamicTools: tools)])
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func onlySelectedReadsBecomeTypedIntentsInStableOrder() throws {
        let tools: [DynamicTool] = [
            .read("countWords", description: #"\(unsafe())"#, argument: "text") { (text: String) in text.count },
            .read("score", description: "", arguments: ("value", "enabled")) { (value: Double, enabled: Bool) in
                enabled ? value : 0
            },
            .read("version", description: "") { "1" },
            .read("privateNote", description: "") { "secret" },
        ]
        let catalog = try catalog(tools)
        let names = ["version", "countWords", "score"]
        let source = try catalog.appIntentSource(exposing: names)
        #expect(try catalog.appIntentSource(exposing: names.reversed()) == source)
        #expect(source.contains("struct ErgonCountWordsIntent: AppIntent"))
        #expect(source.contains(#"@Parameter(title: "Text") var inputText: String"#))
        #expect(source.contains("ReturnsValue<Int>"))
        #expect(source.contains(#""enabled": .bool(inputEnabled), "value": .number(inputValue)"#))
        #expect(source.contains("ToolArguments([:])"))
        #expect(!source.contains("unsafe") && !source.contains("privateNote"))
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func refusesEmptyUnknownConflictingAndUnsupportedSelections() throws {
        let tools: [DynamicTool] = [
            .read("item", description: "") { 1 },
            .read("Item", description: "") { 2 },
            .read("ambiguous", description: "", arguments: ("id", "Id")) { (a: Int, b: Int) in a + b },
            .read("items", description: "") { [1, 2] },
            .approvalRequired(
                "save", description: "", preview: { ActionPreview(title: "Save", detail: "") }, run: { true }),
            DynamicTool(name: "legacy", description: "", arguments: [], effect: .read, run: { _ in "raw" }),
        ]
        let catalog = try catalog(tools)
        typealias Failure = CapabilityCatalog.IntentSourceError
        #expect(throws: Failure.emptySelection) { try catalog.appIntentSource(exposing: []) }
        #expect(throws: CapabilityCatalog.CatalogError.unknownTool("other")) {
            try catalog.appIntentSource(exposing: ["other"])
        }
        for name in ["item", "Item"] {
            #expect(throws: Failure.conflictingType("ErgonItemIntent")) {
                try catalog.appIntentSource(exposing: ["item", name])
            }
        }
        for name in ["save", "items", "legacy", "ambiguous"] {
            #expect(throws: Failure.unsupportedCapability(name)) {
                try catalog.appIntentSource(exposing: ["item", name])
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func rejectsUntrustedNamesBeforeInsertingLiterals() throws {
        let hostile = #"x"); unsafe(); // x"#
        for (name, key) in [(hostile, "valid"), ("valid", #"\(unsafe())"#)] {
            let tool = DynamicTool.read(name, description: "", argument: key) { (value: Int) in value }
            let catalog = try catalog([tool])
            #expect(throws: CapabilityCatalog.IntentSourceError.unsupportedCapability(name)) {
                try catalog.appIntentSource(exposing: [name])
            }
        }
    }
}
