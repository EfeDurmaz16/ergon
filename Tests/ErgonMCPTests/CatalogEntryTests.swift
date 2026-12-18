@testable import ErgonMCP
import Foundation
import Testing

/// The app side of the catalog: the entry an app writes for itself.
@MainActor
struct CatalogEntryTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-catalog-\(UUID())")

    private func actions() -> [DynamicTool] {
        [
            DynamicTool(name: "hoursLogged", description: "Hours on a project", arguments: [], effect: .read, run: { _ in "1" }),
            DynamicTool(name: "logTime", description: "Log time", arguments: [], effect: .irreversible, run: { _ in "ok" }),
            DynamicTool(name: "unselected", description: "Not exposed", arguments: [], effect: .read, run: { _ in "0" }),
        ]
    }

    @Test func idsAreKebabCaseWithoutUnderscores() {
        #expect(CatalogEntry.id(for: "Timesheet") == "timesheet")
        #expect(CatalogEntry.id(for: "MaccyTesting") == "maccy-testing")
        #expect(CatalogEntry.id(for: "My_App 2") == "my-app-2")
        #expect(CatalogEntry.id(for: "URLTool") == "url-tool")
        #expect(CatalogEntry.id(for: "1Password") == "app-1-password")
        #expect(CatalogEntry.id(for: "___") == "app")
    }

    @Test func entryListsOnlySelectedToolsWithEffects() throws {
        let entry = try MCPServer.catalogEntry(
            name: "Timesheet", actions: actions(), reads: ["hoursLogged"], writes: ["logTime"],
            command: ["/Apps/Timesheet", "mcp"])
        #expect(entry.id == "timesheet")
        #expect(entry.command == ["/Apps/Timesheet", "mcp"])
        #expect(entry.tools.map(\.name) == ["hoursLogged", "logTime"])
        #expect(entry.tools.map(\.effect) == ["read", "write"])
        #expect(entry.sdk == MCPServer.sdkVersion)
    }

    @Test func registerWritesOnceAndRewritesOnChange() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var entry = try MCPServer.catalogEntry(
            name: "Timesheet", actions: actions(), reads: ["hoursLogged"], writes: [], command: ["/a", "mcp"])
        #expect(try entry.register(in: directory))
        #expect(try !entry.register(in: directory))
        let file = directory.appending(path: "apps/timesheet.json")
        let decoded = try JSONDecoder().decode(CatalogEntry.self, from: Data(contentsOf: file))
        #expect(decoded == entry)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        entry.command = ["/b", "mcp"]
        #expect(try entry.register(in: directory))
    }

    @Test func directoryHonorsOverride() throws {
        #expect(try CatalogEntry.directory(environment: ["ERGON_CATALOG_DIR": "/tmp/x"]).path == "/tmp/x")
        #expect(try CatalogEntry.directory(environment: [:]).path.hasSuffix("Application Support/Ergon/Catalog"))
    }
}
