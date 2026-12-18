@testable import ErgonMCP
import ErgonCore
import Foundation
import Testing

/// The app side of the catalog: the entry an app writes for itself.
@MainActor
@Suite(.realFoldersUntouched)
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

    /// The contract `ergon catalog` relies on: kebab case, a letter first, at most 32 characters,
    /// never `_`, so `<id>__<tool>` splits at its first `__`.
    @Test func idsMeetTheCatalogNamingContract() {
        let names = ["Timesheet", "MaccyTesting", String(repeating: "Very Long App Name ", count: 5), "9 Lives", "Ünïcode App", "a__b"]
        for name in names {
            let id = CatalogEntry.id(for: name)
            #expect(id.count <= 32, "\(id)")
            #expect(id.wholeMatch(of: /[a-z][a-z0-9]*(-[a-z0-9]+)*/) != nil, "\(id)")
        }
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

    /// What `ergon catalog allow --launch` needs: how to open the app and the socket it listens on.
    @Test func anAppBundleRecordsHowToOpenItAndItsSocket() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appending(path: "Fake.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: String] = ["CFBundleIdentifier": "dev.ergon.fake", "CFBundleExecutable": "Fake"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: directory.appending(path: "Fake.app")))
        let entry = try MCPServer.catalogEntry(
            name: "Fake", actions: actions(), reads: ["hoursLogged"], writes: ["logTime"], command: ["/a", "mcp"],
            liveSocket: "Fake", bundle: bundle)
        #expect(entry.bundleID == "dev.ergon.fake")
        #expect(entry.appPath?.hasSuffix("/Fake.app") == true)
        #expect(entry.socket == (try LiveSocket.path(for: "Fake")))

        // A bare binary has neither, and an app without a live socket records none.
        let bare = try MCPServer.catalogEntry(
            name: "Fake", actions: actions(), reads: ["hoursLogged"], writes: [], command: ["/a", "mcp"],
            bundle: Bundle(path: "/usr/bin")!)
        #expect(bare.bundleID == nil && bare.appPath == nil && bare.socket == nil)
    }

    /// `apps/<id>.json` is a contract with `ergon catalog` and the access pane
    /// (docs/local-catalog.md, "File contract"). Unset optional fields are left out.
    @Test func theEntryFileIsByteForByteStable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var entry = CatalogEntry(
            name: "Timesheet", command: ["/Applications/Timesheet.app/Contents/MacOS/Timesheet", "mcp"],
            tools: [.init(name: "logMinutes", effect: "write", description: "Log minutes"),
                    .init(name: "hoursLogged", effect: "read", description: "Hours")],
            bundleID: "com.example.Timesheet", appPath: "/Applications/Timesheet.app")
        entry.sdk = "0.1.0"
        try entry.register(in: directory)
        let text = try String(contentsOf: directory.appending(path: "apps/timesheet.json"), encoding: .utf8)
        #expect(text == #"""
            {
              "appPath" : "/Applications/Timesheet.app",
              "bundleID" : "com.example.Timesheet",
              "command" : [
                "/Applications/Timesheet.app/Contents/MacOS/Timesheet",
                "mcp"
              ],
              "format" : 1,
              "id" : "timesheet",
              "name" : "Timesheet",
              "sdk" : "0.1.0",
              "tools" : [
                {
                  "description" : "Hours",
                  "effect" : "read",
                  "name" : "hoursLogged"
                },
                {
                  "description" : "Log minutes",
                  "effect" : "write",
                  "name" : "logMinutes"
                }
              ]
            }

            """#)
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
        #expect(try CatalogEntry.directory(environment: [:], testRun: false).path.hasSuffix("Application Support/Ergon/Catalog"))
        // In a test process the default is never the user's catalog.
        #expect(try CatalogEntry.directory(environment: [:]).path == TestFolders.root.appending(path: "Catalog").path)
        #expect(TestFolders.isTestRun)
    }
}
