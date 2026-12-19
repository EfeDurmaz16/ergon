import Foundation
import Testing

@testable import Ergon

@MainActor
struct LocalToolSelectionTests {
    @available(macOS 26.0, iOS 26.1, *)
    private func tool(_ name: String, _ description: String = "Read a storage sensor.") -> DynamicTool {
        DynamicTool(name: name, description: description, arguments: [], effect: .read) { _ in
            Issue.record("Selection must not run tools.")
            throw TestError.boom
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    private func tools() -> [Toolset] {
        [
            Toolset(
                name: "text", description: "",
                dynamicTools: [
                    tool("countWords", "Count the words in a supplied string. Requires text as input."),
                    tool("privateDocument", "Read a private document."),
                ]),
            Toolset(name: "storage", description: "", dynamicTools: (1...100).map { tool("sensor\($0)") }),
            Toolset(
                name: "editor", description: "",
                dynamicTools: [
                    tool("getSelection", "Get the selected text in the editor.")
                ]),
        ]
    }

    private let allowed = ["countWords"] + (1...100).map { "sensor\($0)" } + ["getSelection"]

    @available(macOS 26.0, iOS 26.1, *)
    @Test func selectsAcrossBatchesWithoutCallingTools() async throws {
        var seen = [String]()
        let selected = try await Ergon.selectLocalTools(for: "count words", toolsets: tools(), allowing: allowed) {
            _, batch, final in
            let names = batch.map(\.name)
            #expect(names.count <= 20 && !names.contains("privateDocument"))
            if final {
                #expect(names == ["countWords", "getSelection"])
                return names.reversed()
            }
            seen += names
            return names.filter { !$0.hasPrefix("sensor") }
        }
        #expect(seen == allowed)
        #expect(selected == ["getSelection", "countWords"])
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func invalidHostInputFailsBeforeRanking() async {
        for (request, names) in [
            (" ", allowed), ("test", []), ("test", ["missing"]), ("test", ["countWords", "countWords"]),
        ] {
            await #expect(throws: (any Error).self) {
                try await Ergon.selectLocalTools(for: request, toolsets: tools(), allowing: names) { _, _, _ in
                    Issue.record("Invalid request reached the ranker.")
                    return ["countWords"]
                }
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func rejectsInvalidAndOutOfBatchSelections() async {
        for picks in [[], ["privateDocument"], ["getSelection"], ["sensor1", "sensor1"], Array(allowed.prefix(6))] {
            await #expect(throws: (any Error).self) {
                try await Ergon.selectLocalTools(for: "test", toolsets: tools(), allowing: allowed) { _, _, _ in picks }
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func rejectsFailedRankingAndUnselectedFinalPicks() async {
        await #expect(throws: TestError.self) {
            try await Ergon.selectLocalTools(for: "test", toolsets: tools(), allowing: allowed) { _, batch, final in
                if final { throw TestError.boom }
                return [batch[0].name]
            }
        }
        await #expect(throws: CapabilityCatalog.CatalogError.unknownTool("sensor1")) {
            try await Ergon.selectLocalTools(for: "test", toolsets: tools(), allowing: allowed) { _, batch, final in
                final ? ["sensor1"] : [batch[0].name]
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_LOCAL_SELECTION"] == "1"))
    func realLocalSelection() async throws {
        let result = try await Ergon.selectLocalTools(
            for: "Count the words in the selected text.", toolsets: tools(), allowing: allowed)
        #expect(result == ["getSelection", "countWords"])
        let single = try await Ergon.selectLocalTools(
            for: "Get the selected text from the editor.", toolsets: tools(), allowing: ["countWords", "getSelection"])
        #expect(single == ["getSelection"])
    }
}
