import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let python = "/usr/bin/python3"
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// MCP resources through `ergon catalog mcp`. Two copies of the fake app, `fake` and `other`, each
/// serve their own `ergon://fake/about` (both fixtures are named "fake"), so a read that reached
/// the wrong app would show the wrong log path. Headless: no app is opened.
@Suite("Resources through the catalog", .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct ResourceTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var targets: [LaunchTarget] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var notifications: [String] { lock.withLock { lines } }
        func launched(_ target: LaunchTarget) { lock.withLock { targets.append(target) } }
        var launches: [LaunchTarget] { lock.withLock { targets } }
    }

    let catalog = TempCatalog()
    let folder = "/tmp/ergon-rs-\(UUID().uuidString.prefix(8))"
    let state: String

    init() throws {
        state = folder + "/state"
        try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
    }

    func log(_ app: String) -> String { catalog.root.appending(path: "\(app).log").path }

    /// Registers `app` as the fake app behind its own script, so deleting the script deletes the app.
    @discardableResult
    func install(_ app: String, socket: String? = nil) throws -> String {
        let binary = folder + "/" + app
        let script = "#!/bin/sh\nexec \(python) -I '\(fixtures.appending(path: "fake_app.py").path)' \"$@\"\n"
        try Data(script.utf8).write(to: URL(filePath: binary))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        try catalog.register(AppEntry(
            id: app, name: app.capitalized, command: [binary, log(app), "mcp"],
            tools: [AppEntry.Tool(name: "echo", effect: .read), AppEntry.Tool(name: "save", effect: .write)],
            bundleID: socket == nil ? nil : "dev.ergon.\(app)", socket: socket))
        return binary
    }

    func server(
        _ box: Box = Box(), client: String = "codex-mcp-client", about: String? = "Echoes text for tests."
    ) async throws -> CatalogServer {
        var environment = ["PATH": "/usr/bin:/bin", "FAKE_APP_STATE": state]
        if let about { environment["FAKE_APP_ABOUT"] = about }
        let server = CatalogServer(
            store: catalog.store, environment: environment, callTimeout: .seconds(10), notify: { box.add($0) },
            log: { _ in }, openExecutables: { [] }, launcher: { box.launched($0) }, launchTimeout: .milliseconds(200))
        let hello = try await request(
            server, 1, "initialize",
            ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": .string(client), "version": "1"]])
        #expect(hello["result"]?["capabilities"]?["resources"]?["listChanged"] == true)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return server
    }

    func request(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: JSON = [:]) async throws -> JSON {
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params] as JSON
        return try JSON.parse(#require(await server.handle(line.compactText)))
    }

    func list(_ server: CatalogServer, _ id: Int64) async throws -> [String] {
        (try await request(server, id, "resources/list")["result"]?["resources"]?.arrayValue ?? []).compactMap {
            $0["uri"]?.stringValue
        }
    }

    func read(_ server: CatalogServer, _ id: Int64, _ uri: String) async throws -> JSON {
        try await request(server, id, "resources/read", ["uri": .string(uri)])
    }

    func code(_ reply: JSON) -> String? { reply["error"]?["data"]?["dev.ergon/error"]?["code"]?.stringValue }

    /// The URIs the app was asked to read, from its own log.
    func reads(_ app: String) -> [String] {
        ((try? String(contentsOfFile: log(app), encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            guard let message = try? JSON.parse(String($0)), message["method"] == "resources/read" else { return nil }
            return message["params"]?["uri"]?.stringValue
        }
    }

    func cleanUp(_ servers: CatalogServer...) async {
        for server in servers { await server.shutdown() }
        catalog.remove()
        try? FileManager.default.removeItem(atPath: folder)
    }

    @Test func aGrantedAppsAboutIsListedAndReadUnderItsCatalogAddress() async throws {
        try install("fake")
        try catalog.store.allow("fake", client: "codex")
        let server = try await server()
        let listed = try await request(server, 2, "resources/list")
        #expect(listed["result"]?["resources"] == [[
            "uri": "ergon://fake/about", "name": "about", "title": "About Fake",
            "description": "[Fake] What Fake is.", "mimeType": "text/markdown",
        ]])
        #expect(try await request(server, 3, "resources/templates/list")["result"]?["resourceTemplates"] == [])

        let page = try await read(server, 4, "ergon://fake/about")
        let content = try #require(page["result"]?["contents"]?[0])
        #expect(content["uri"] == "ergon://fake/about")
        #expect(content["text"]?.stringValue?.contains("Echoes text for tests.") == true)
        #expect(reads("fake") == ["ergon://fake/about"])

        // Another client has no grant: it sees no resources and cannot read this one.
        let claude = try await self.server(client: "claude-ai")
        #expect(try await list(claude, 2) == [])
        #expect(code(try await read(claude, 3, "ergon://fake/about")) == CatalogServer.ErrorCode.unknownResource)
        await cleanUp(server, claude)
    }

    /// Both fixtures call their page `ergon://fake/about`. The catalog names them by app id and
    /// sends each read only to the app the address names.
    @Test func oneAppsAddressNeverReachesAnother() async throws {
        try install("fake")
        try install("other")
        try catalog.store.allow("fake")
        try catalog.store.allow("other")
        let server = try await server()
        #expect(try await list(server, 2) == ["ergon://fake/about", "ergon://other/about"])

        let page = try await read(server, 3, "ergon://other/about")
        #expect(page["result"]?["contents"]?[0]?["uri"] == "ergon://other/about")
        #expect(page["result"]?["contents"]?[0]?["text"]?.stringValue?.hasPrefix("# Other\n") == true)
        // The app was asked for its own address, and only the other app was asked.
        #expect(reads("other") == ["ergon://fake/about"])
        #expect(reads("fake") == [])

        try catalog.store.deny("other")
        #expect(code(try await read(server, 4, "ergon://other/about")) == CatalogServer.ErrorCode.unknownResource)
        #expect(reads("other").count == 1)
        await cleanUp(server)
    }

    /// Only what the app lists is ever asked of it, and only `ergon://<app>/<path>` is routed.
    @Test func anAddressTheAppDoesNotListIsRefusedWithoutAskingIt() async throws {
        try install("fake")
        try catalog.store.allow("fake")
        let server = try await server()
        for uri in ["ergon://fake/secret", "ergon://fake/../other/about", "ergon://fake", "ergon:///about",
            "file:///etc/passwd", "ergon://nobody/about", "ERGON://fake/about"]
        {
            #expect(code(try await read(server, 2, uri)) == CatalogServer.ErrorCode.unknownResource, "\(uri)")
        }
        #expect(try await read(server, 3, "ergon://fake/secret")["error"]?["code"] == -32002)
        #expect(reads("fake") == [])
        #expect(try await request(server, 4, "resources/read")["error"]?["code"] == -32602)
        await cleanUp(server)
    }

    /// The app's own page names every action it has. Through the catalog a client reads a page
    /// the catalog writes from its grant, so an action it was not granted is never named.
    @Test func anUngrantedActionIsNeverNamedInTheAbout() async throws {
        try install("fake")
        try catalog.store.allow("fake", client: "codex")
        try catalog.store.allow("fake", writes: true, client: "cursor")
        func page(_ client: String, about: String = "Echoes text for tests.") async throws -> String {
            let server = try await server(client: client, about: about)
            let reply = try await read(server, 2, "ergon://fake/about")
            await server.shutdown()
            return try #require(reply["result"]?["contents"]?[0]?["text"]?.stringValue)
        }
        func names(_ text: String, _ tool: String) -> Bool {
            text.contains("`\(tool)`") || text.contains("fake__\(tool)") || text.contains(" \(tool):")
        }

        let reader = try await page("codex-mcp-client")
        #expect(reader.contains("Echoes text for tests."))
        #expect(reader.contains("`fake__echo`: Echo text"))
        #expect(!names(reader, "save") && !reader.contains("Save text"))
        #expect(!names(reader, "extra") && !reader.contains("Not allowed"))
        #expect(!reader.contains("log: "))

        let writer = try await page("cursor")
        #expect(writer.contains("`fake__save`: Save text"))
        #expect(writer.contains("wait until the user approves them in Fake"))
        #expect(!names(writer, "extra") && !writer.contains("Not allowed"))

        // A summary that names an ungranted action is left out whole, not edited.
        let leaky = try await page("codex-mcp-client", about: "Echoes text; `save` keeps it.")
        #expect(!leaky.contains("keeps it") && !names(leaky, "save"))
        #expect(leaky.contains("`fake__echo`"))

        // A client with no grant gets no page at all.
        let stranger = try await server(client: "claude-ai")
        #expect(try await list(stranger, 2) == [])
        #expect(code(try await read(stranger, 3, "ergon://fake/about")) == CatalogServer.ErrorCode.unknownResource)
        await cleanUp(stranger)
    }

    @Test func anAppWithoutAnAboutHasNoResources() async throws {
        try install("fake")
        try catalog.store.allow("fake")
        let server = try await server(about: nil)
        #expect(try await list(server, 2) == [])
        #expect(code(try await read(server, 3, "ergon://fake/about")) == CatalogServer.ErrorCode.unknownResource)
        await cleanUp(server)
    }

    @Test func aMissingOrQuittingAppFailsClearlyAndRecovers() async throws {
        let binary = try install("fake")
        try catalog.store.allow("fake")
        let server = try await server()
        #expect(try await read(server, 2, "ergon://fake/about")["result"] != nil)

        FileManager.default.createFile(atPath: state + "/crash", contents: nil)
        let crashed = try await read(server, 3, "ergon://fake/about")
        #expect(code(crashed) == CatalogServer.ErrorCode.appUnreachable)
        #expect(crashed["error"]?["code"] == -32603)
        try FileManager.default.removeItem(atPath: state + "/crash")
        #expect(try await read(server, 4, "ergon://fake/about")["result"] != nil)

        try FileManager.default.removeItem(atPath: binary)
        #expect(try await list(server, 5) == [])
        #expect(code(try await read(server, 6, "ergon://fake/about")) == CatalogServer.ErrorCode.appMissing)
        await cleanUp(server)
    }

    /// A read never opens a closed app, even with a `--launch` grant: the app's `mcp` serves it.
    @Test func aReadNeverOpensTheApp() async throws {
        try install("fake", socket: folder + "/fake.sock")
        try catalog.store.allow("fake", writes: true, launch: true)
        let box = Box()
        let server = try await server(box)
        #expect(try await read(server, 2, "ergon://fake/about")["result"] != nil)
        #expect(box.launches.isEmpty)
        await cleanUp(server)
    }

    @Test func grantChangesNotifyBothListsAndADamagedAllowlistSaysSo() async throws {
        try install("fake")
        try catalog.store.allow("fake")
        let box = Box()
        let server = try await server(box)
        #expect(try await list(server, 2) == ["ergon://fake/about"])
        try catalog.store.deny("fake")
        await server.checkForChanges()
        #expect(box.notifications == [
            #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/resources/list_changed"}"#,
        ])
        #expect(try await list(server, 3) == [])

        try Data("{".utf8).write(to: catalog.root.appending(path: "allowed.json"))
        #expect(code(try await read(server, 4, "ergon://fake/about")) == CatalogServer.ErrorCode.allowlistUnreadable)
        #expect(try await list(server, 5) == [])
        await cleanUp(server)
    }
}
