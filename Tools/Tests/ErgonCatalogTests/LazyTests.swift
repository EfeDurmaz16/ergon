import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let python = "/usr/bin/python3"
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// Lazy exposure: a client sees the catalog's three tools and the tools of the apps it activated.
/// Grants and effects decide as in eager mode. Headless: fake apps, no app is opened.
@Suite("Lazy exposure", .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct LazyTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var changes: Int { lock.withLock { lines.filter { $0.contains("notifications/tools/list_changed") }.count } }
    }

    let catalog = TempCatalog()
    let folder = "/tmp/ergon-lz-\(UUID().uuidString.prefix(8))"

    init() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    func log(_ app: String) -> String { folder + "/\(app).log" }

    /// The fake app behind its own script, registered with descriptions as an Ergon app writes them.
    func install(_ id: String, name: String, tools: [(String, Effect, String)]) throws {
        let binary = folder + "/" + id
        let script = "#!/bin/sh\nexec \(python) -I '\(fixtures.appending(path: "fake_app.py").path)' \"$@\"\n"
        try Data(script.utf8).write(to: URL(filePath: binary))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        try catalog.register(AppEntry(
            id: id, name: name, command: [binary, log(id), "mcp"],
            tools: tools.map { AppEntry.Tool(name: $0.0, effect: $0.1, description: $0.2) }))
    }

    /// Two apps. Only `echo` and `save` exist in the fixture's own list, so only they can be listed.
    func installTwo() throws {
        try install("notes", name: "Notes", tools: [("echo", .read, "Find a note by its title"), ("save", .write, "Save a note")])
        try install("timer", name: "Timer", tools: [("echo", .read, "Hours logged on a project")])
    }

    func server(_ box: Box = Box(), client: String = "codex-mcp-client", exposure: Exposure? = .lazy) async throws -> CatalogServer {
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin"], callTimeout: .seconds(10),
            notify: { box.add($0) }, log: { _ in }, openExecutables: { [] }, launcher: { _ in },
            launchTimeout: .milliseconds(200), exposure: exposure)
        _ = try await request(
            server, 1, "initialize",
            ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": .string(client), "version": "1"]])
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return server
    }

    func request(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: JSON = [:]) async throws -> JSON {
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params] as JSON
        return try JSON.parse(#require(await server.handle(line.compactText)))
    }

    func names(_ server: CatalogServer, _ id: Int64) async throws -> [String] {
        (try await request(server, id, "tools/list")["result"]?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
    }

    func tool(_ server: CatalogServer, _ id: Int64, _ name: String, _ arguments: JSON = [:]) async throws -> JSON {
        try await request(server, id, "tools/call", ["name": .string(name), "arguments": arguments])
    }

    func search(_ server: CatalogServer, _ id: Int64, _ query: String) async throws -> [String] {
        let reply = try await tool(server, id, CatalogServer.searchTool, ["query": .string(query)])
        return (reply["result"]?["structuredContent"]?["value"]?.arrayValue ?? []).compactMap { hit in
            guard let tool = hit["tool"]?.stringValue, let effect = hit["effect"]?.stringValue else { return nil }
            return "\(tool) \(effect)"
        }
    }

    /// Whether the app's server was ever started.
    func started(_ app: String) -> Bool { FileManager.default.fileExists(atPath: log(app)) }

    func cleanUp(_ servers: CatalogServer...) async {
        for server in servers { await server.shutdown() }
        catalog.remove()
        try? FileManager.default.removeItem(atPath: folder)
    }

    @Test func searchFindsGrantedActionsWithoutStartingAnApp() async throws {
        try installTwo()
        try catalog.store.allow("notes")
        try catalog.store.allow("timer")
        let server = try await server()
        #expect(try await names(server, 2) == ["ergon_apps", "ergon_search", "ergon_activate"])

        #expect(try await search(server, 3, "find note") == ["notes__echo read"])
        #expect(try await search(server, 4, "hours project") == ["timer__echo read"])
        // `save` is a write the grant does not cover: never found.
        #expect(try await search(server, 5, "save") == [])
        #expect(try await search(server, 6, "timer") == ["timer__echo read"])
        #expect(try await tool(server, 7, CatalogServer.searchTool, ["query": " "])["error"]?["code"] == -32602)
        #expect(!started("notes") && !started("timer"))
        await cleanUp(server)
    }

    @Test func activatingListsAnAppsToolsAndSaysTheListChanged() async throws {
        try installTwo()
        try catalog.store.allow("notes", writes: true)
        try catalog.store.allow("timer")
        let box = Box()
        let server = try await server(box)
        #expect(try await search(server, 2, "note") == ["notes__echo read", "notes__save write"])

        let reply = try await tool(server, 3, CatalogServer.activateTool, ["apps": ["notes"]])
        #expect(reply["result"]?["structuredContent"]?["value"]?["tools"] == ["notes__echo", "notes__save"])
        #expect(box.changes == 1)
        #expect(try await names(server, 4) == ["ergon_apps", "ergon_search", "ergon_activate", "notes__echo", "notes__save"])
        // Activating again changes nothing and says nothing.
        _ = try await tool(server, 5, CatalogServer.activateTool, ["apps": ["notes"]])
        #expect(box.changes == 1)
        let apps = try await tool(server, 6, CatalogServer.appsTool)["result"]?["structuredContent"]?["value"]?.arrayValue ?? []
        #expect(apps.map { $0["active"] } == [true, false])

        // An app the client may not use cannot be activated.
        for id in ["nobody", "Notes"] {
            let refused = try await tool(server, 7, CatalogServer.activateTool, ["apps": .array([.string(id)])])
            #expect(refused["result"]?["_meta"]?["dev.ergon/error"]?["code"] == .string(CatalogServer.ErrorCode.unknownApp))
        }
        #expect(box.changes == 1)
        await cleanUp(server)
    }

    /// Lazy mode lists less; it refuses nothing a grant allows. A call by name activates the app.
    @Test func aGrantedToolCalledByNameRunsAndActivatesItsApp() async throws {
        try installTwo()
        try catalog.store.allow("timer")
        let box = Box()
        let server = try await server(box)
        let reply = try await tool(server, 2, "timer__echo", ["text": "hi"])
        #expect(reply["result"]?["structuredContent"]?["value"] == "hi")
        #expect(box.changes == 1)
        #expect(try await names(server, 3).contains("timer__echo"))
        // Not granted: refused exactly as in eager mode, and nothing is activated.
        #expect(try await tool(server, 4, "notes__echo", ["text": "hi"])["error"]?["data"]?["dev.ergon/error"]?["code"] == "unknown_tool")
        #expect(box.changes == 1 && !started("notes"))
        await cleanUp(server)
    }

    /// The mode comes from `--lazy`/`--eager`, else `exposure` in allowed.json for this client.
    @Test func theModeIsPickedPerClientAndTheFlagWins() async throws {
        try installTwo()
        try catalog.store.allow("timer")
        #expect(try catalog.store.setExposure(.lazy, client: "codex"))
        #expect(try !catalog.store.setExposure(.lazy, client: "codex"))
        let codex = try await server(exposure: nil)
        let cursor = try await server(client: "cursor-vscode", exposure: nil)
        let forced = try await server(exposure: .eager)
        #expect(try await names(codex, 2) == ["ergon_apps", "ergon_search", "ergon_activate"])
        #expect(try await names(cursor, 2) == ["ergon_apps", "timer__echo"])
        #expect(try await names(forced, 2) == ["ergon_apps", "timer__echo"])
        // In eager mode the lazy tools do not exist.
        #expect(try await tool(cursor, 3, CatalogServer.searchTool, ["query": "x"])["error"]?["data"]?["dev.ergon/error"]?["code"] == "unknown_tool")

        // `*` covers every client; a client key wins over it. Removing the setting returns to eager.
        try catalog.store.setExposure(.lazy)
        #expect(try await names(cursor, 4) == ["ergon_apps", "ergon_search", "ergon_activate"])
        try catalog.store.setExposure(.eager, client: "cursor")
        #expect(try await names(cursor, 5) == ["ergon_apps", "timer__echo"])
        try catalog.store.setExposure(nil)
        try catalog.store.setExposure(nil, client: "cursor")
        try catalog.store.setExposure(nil, client: "codex")
        #expect(try catalog.store.allowList().exposure == nil)
        #expect(try await names(codex, 6) == ["ergon_apps", "timer__echo"])
        await cleanUp(codex, cursor, forced)
    }

    @Test func wordsSplitNamesAndText() {
        #expect(CatalogServer.words("logMinutes") == ["log", "minutes"])
        #expect(CatalogServer.words("get_clipboard_item, v2") == ["get", "clipboard", "item", "v2"])
        #expect(CatalogServer.words("Hours logged on a project") == ["hours", "logged", "on", "a", "project"])
    }
}

@Suite("Exposure in allowed.json")
struct ExposureFileTests {
    let catalog = TempCatalog()

    @Test func exposureIsAdditiveAndAnUnknownModeIsIgnored() throws {
        defer { catalog.remove() }
        try catalog.store.setExposure(.lazy, client: "codex")
        let text = try String(contentsOf: catalog.root.appending(path: "allowed.json"), encoding: .utf8)
        #expect(text == """
            {
              "apps" : {

              },
              "clients" : {

              },
              "exposure" : {
                "codex" : "lazy"
              },
              "format" : 1
            }

            """)
        // A mode a later version adds does not make the file unreadable; it is ignored.
        let later = #"{"format":1,"apps":{},"exposure":{"codex":"auto","*":"lazy"}}"#
        let decoded = try JSONDecoder().decode(AllowList.self, from: Data(later.utf8))
        #expect(decoded.exposure == ["*": .lazy])
        #expect(decoded.exposure(for: "codex-mcp-client") == .lazy)
        #expect(throws: CatalogError.self) { try catalog.store.setExposure(.lazy, client: "Not Valid") }
    }
}
