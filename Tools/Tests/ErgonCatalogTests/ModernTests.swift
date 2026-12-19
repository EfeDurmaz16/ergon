import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// The catalog toward a client on MCP 2026-07-28, on 2025-11-25, and on both over one
/// connection. Toward the apps it keeps speaking 2025-11-25. Headless: fake apps only.
@Suite("MCP 2026-07-28", .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct ModernTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [JSON] { lock.withLock { lines.compactMap { try? JSON.parse($0) } } }
        func clear() { lock.withLock { lines = [] } }
    }

    let catalog = TempCatalog()
    let folder = "/tmp/ergon-md-\(UUID().uuidString.prefix(8))"

    init() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    var log: String { folder + "/fake.log" }

    func install(_ id: String = "fake") throws {
        let binary = folder + "/" + id
        let script = "#!/bin/sh\nexec \(python) -I '\(fixtures.appending(path: "fake_app.py").path)' \"$@\"\n"
        try Data(script.utf8).write(to: URL(filePath: binary))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        try catalog.register(AppEntry(
            id: id, name: "Fake", command: [binary, folder + "/\(id).log", "mcp"],
            tools: [.init(name: "echo", effect: .read, description: "Echo text back"), .init(name: "save", effect: .write)]))
    }

    func server(_ box: Box = Box(), exposure: Exposure? = nil) -> CatalogServer {
        CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin"], callTimeout: .seconds(10),
            notify: { box.add($0) }, log: { _ in }, openExecutables: { [] }, launcher: { _ in },
            launchTimeout: .milliseconds(200), exposure: exposure)
    }

    /// The `_meta` of a 2026-07-28 request.
    func modern(_ client: String? = "codex-mcp-client", version: String = "2026-07-28") -> JSON {
        var meta: [String: JSON] = [
            "io.modelcontextprotocol/protocolVersion": .string(version), "io.modelcontextprotocol/clientCapabilities": [:],
        ]
        if let client { meta["io.modelcontextprotocol/clientInfo"] = ["name": .string(client), "version": "1"] }
        return .object(meta)
    }

    func ask(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: [String: JSON] = [:], meta: JSON? = nil) async throws
        -> JSON
    {
        var params = params
        if let meta { params["_meta"] = meta }
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": .object(params)] as JSON
        return try JSON.parse(#require(await server.handle(line.compactText)))
    }

    func names(_ reply: JSON) -> [String] {
        (reply["result"]?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
    }

    func cleanUp(_ servers: CatalogServer...) async {
        for server in servers { await server.shutdown() }
        catalog.remove()
        try? FileManager.default.removeItem(atPath: folder)
    }

    @Test func discoverAndEveryModernResultCarryWhatTheRevisionRequires() async throws {
        try install()
        try catalog.store.allow("fake")
        let server = server()
        let discover = try await ask(server, 1, "server/discover", meta: modern())
        let result = try #require(discover["result"])
        #expect(result["resultType"] == "complete")
        #expect(result["supportedVersions"] == ["2026-07-28", "2025-11-25"])
        #expect(result["capabilities"] == ["tools": ["listChanged": true], "resources": ["listChanged": true]])
        #expect(result["ttlMs"] == 0 && result["cacheScope"] == "private")
        #expect(result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "ergon-catalog")
        #expect(result["instructions"]?.stringValue?.contains("<app>__<tool>") == true)

        // No initialize: straight to work.
        let list = try await ask(server, 2, "tools/list", meta: modern())
        #expect(names(list) == ["ergon_apps", "fake__echo"])
        #expect(list["result"]?["resultType"] == "complete" && list["result"]?["ttlMs"] == 0 && list["result"]?["cacheScope"] == "private")
        let call = try await ask(server, 3, "tools/call", ["name": "fake__echo", "arguments": ["text": "hi"]], meta: modern())
        #expect(call["result"]?["structuredContent"]?["value"] == "hi")
        #expect(call["result"]?["resultType"] == "complete" && call["result"]?["ttlMs"] == nil)
        #expect(call["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"] != nil)
        // A tool error keeps its own `_meta` code next to the server's name.
        let failed = try await ask(server, 4, "tools/call", ["name": "fake__save", "arguments": [:]], meta: modern())
        #expect(failed["error"]?["data"]?["dev.ergon/error"]?["code"] == "unknown_tool")
        for (id, method) in [(5, "resources/list"), (6, "resources/templates/list")] {
            let reply = try await ask(server, Int64(id), method, meta: modern())
            #expect(reply["result"]?["resultType"] == "complete" && reply["result"]?["ttlMs"] == 0, "\(method)")
        }
        await cleanUp(server)
    }

    /// Grants, labels and the exposure mode follow the client named in each request.
    @Test func theClientIsNamedByEachRequest() async throws {
        try install()
        try catalog.store.allow("fake", client: "codex")
        let server = server()
        #expect(names(try await ask(server, 1, "tools/list", meta: modern("codex-mcp-client"))) == ["ergon_apps", "fake__echo"])
        #expect(names(try await ask(server, 2, "tools/list", meta: modern("cursor-vscode"))) == ["ergon_apps"])
        #expect(names(try await ask(server, 3, "tools/list", meta: modern(nil))) == ["ergon_apps"])
        // Nothing carries over from an earlier request.
        #expect(names(try await ask(server, 4, "tools/list", meta: modern("codex-mcp-client"))).count == 2)
        let refused = try await ask(server, 5, "tools/call", ["name": "fake__echo", "arguments": ["text": "a"]], meta: modern(nil))
        #expect(refused["error"]?["data"]?["dev.ergon/error"]?["code"] == "unknown_tool")
        _ = try await ask(server, 6, "tools/call", ["name": "fake__echo", "arguments": ["text": "a"]], meta: modern("codex-mcp-client"))
        // Toward the app the catalog spoke 2025-11-25 and named the client as before.
        let sent = try String(contentsOfFile: folder + "/fake.log", encoding: .utf8).split(separator: "\n").map { try JSON.parse(String($0)) }
        let hello = try #require(sent.first { $0["method"] == "initialize" })
        #expect(hello["params"]?["protocolVersion"] == "2025-11-25")
        #expect(hello["params"]?["clientInfo"]?["name"] == "codex-mcp-client via Ergon catalog")
        let call = try #require(sent.first { $0["method"] == "tools/call" })
        #expect(call["params"]?["_meta"] == nil)

        // The exposure mode is per client too.
        try catalog.store.setExposure(.lazy, client: "codex")
        #expect(names(try await ask(server, 7, "tools/list", meta: modern("codex-mcp-client"))) == ["ergon_apps", "ergon_search", "ergon_activate"])
        await cleanUp(server)
    }

    @Test func requestsThatBreakTheRulesGetTheRevisionsCodes() async throws {
        try install()
        try catalog.store.allow("fake")
        let server = server()
        let unknown = try await ask(server, 1, "server/discover", meta: modern(version: "2027-01-01"))
        #expect(unknown["error"]?["code"] == -32022)
        #expect(unknown["error"]?["data"] == ["supported": ["2026-07-28", "2025-11-25"], "requested": "2027-01-01"])
        #expect(try await ask(server, 2, "tools/list", meta: modern(version: "2025-11-25"))["error"]?["code"] == -32022)
        // Capabilities are required on every request.
        let bare: JSON = ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]
        #expect(try await ask(server, 3, "tools/list", meta: bare)["error"]?["code"] == -32602)
        // The other per-request fields without the version: invalid params.
        let noVersion: JSON = ["io.modelcontextprotocol/clientCapabilities": [:]]
        #expect(try await ask(server, 4, "tools/list", meta: noVersion)["error"]?["code"] == -32602)
        // What the revision removed.
        #expect(try await ask(server, 5, "ping", meta: modern())["error"]?["code"] == -32601)
        let hello: [String: JSON] = ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "x", "version": "1"]]
        #expect(try await ask(server, 6, "initialize", hello, meta: modern())["error"]?["code"] == -32601)
        // Resource not found is -32602 now, with the same code in `data`.
        let missing = try await ask(server, 7, "resources/read", ["uri": "ergon://nobody/about"], meta: modern())
        #expect(missing["error"]?["code"] == -32602 && missing["error"]?["data"]?["dev.ergon/error"]?["code"] == "unknown_resource")
        #expect(try await ask(server, 8, "resources/read", ["uri": "ergon://nobody/about"])["error"]?["code"] == -32002)
        await cleanUp(server)
    }

    @Test func aLegacyClientIsServedAsBeforeAndMayFallBackAfterAProbe() async throws {
        try install()
        try catalog.store.allow("fake")
        let server = server()
        // Probe first, as a dual-era client does on stdio.
        #expect(try await ask(server, 1, "server/discover", meta: modern())["result"]?["resultType"] == "complete")
        // Fall back to the handshake anyway on the same connection.
        let hello = try await ask(
            server, 2, "initialize",
            ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "codex-mcp-client", "version": "1"]])
        #expect(hello["result"]?["protocolVersion"] == "2025-11-25" && hello["result"]?["resultType"] == nil)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(try await ask(server, 3, "ping")["result"] == [:])
        let list = try await ask(server, 4, "tools/list")
        #expect(names(list) == ["ergon_apps", "fake__echo"] && list["result"]?["resultType"] == nil && list["result"]?["ttlMs"] == nil)
        // A legacy request may carry other keys under the same prefix.
        let tagged = try await ask(server, 5, "tools/list", meta: ["io.modelcontextprotocol/related-task": ["taskId": "t1"]])
        #expect(tagged["result"]?["resultType"] == nil && tagged["error"] == nil)
        // A modern request on that connection is still served the modern way.
        #expect(try await ask(server, 6, "tools/list", meta: modern())["result"]?["resultType"] == "complete")
        // Discover without a version is not a modern request: a legacy client gets "method not found".
        #expect(try await ask(server, 7, "server/discover")["error"]?["code"] == -32601)
        await cleanUp(server)
    }

    /// list_changed goes only to a stream that asked for it, tagged with its id.
    @Test func listChangedReachesOnlyAnOpenSubscription() async throws {
        try install()
        try install("other")
        try catalog.store.allow("fake")
        let box = Box()
        let server = server(box)
        let none = await server.handle(
            (["jsonrpc": "2.0", "id": "listen-1", "method": "subscriptions/listen",
              "params": ["_meta": modern(), "notifications": ["toolsListChanged": true, "promptsListChanged": true]]] as JSON).compactText)
        #expect(none == nil, "the stream stays open")
        let ack = try #require(box.all.first)
        #expect(ack["method"] == "notifications/subscriptions/acknowledged")
        #expect(ack["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"] == "listen-1")
        #expect(ack["params"]?["notifications"] == ["toolsListChanged": true], "only what is honored")
        box.clear()

        try catalog.store.allow("other")
        await server.checkForChanges()
        #expect(box.all == [[
            "jsonrpc": "2.0", "method": "notifications/tools/list_changed",
            "params": ["_meta": ["io.modelcontextprotocol/subscriptionId": "listen-1"]],
        ]])
        // Cancelled: nothing more, and no reply to the cancellation.
        box.clear()
        #expect(await server.handle(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"listen-1"}}"#) == nil)
        try catalog.store.deny("other")
        await server.checkForChanges()
        #expect(box.all.isEmpty)

        // A stream still open when the catalog stops gets its completion result.
        _ = await server.handle(
            (["jsonrpc": "2.0", "id": 9, "method": "subscriptions/listen",
              "params": ["_meta": modern(), "notifications": ["resourcesListChanged": true]]] as JSON).compactText)
        box.clear()
        await cleanUp(server)
        let end = try #require(box.all.first)
        #expect(end["id"] == 9 && end["result"]?["resultType"] == "complete")
        #expect(end["result"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"] == 9)
    }

    /// The list must not change as a side effect of other requests, so a lazy client activates
    /// by getting the tools back from `ergon_activate`.
    @Test func lazyModeKeepsTheListAndActivateReturnsTheTools() async throws {
        try install()
        try catalog.store.allow("fake")
        let box = Box()
        let server = server(box, exposure: .lazy)
        let three = ["ergon_apps", "ergon_search", "ergon_activate"]
        #expect(names(try await ask(server, 1, "tools/list", meta: modern())) == three)
        let search = try await ask(server, 2, "tools/call", ["name": "ergon_search", "arguments": ["query": "echo"]], meta: modern())
        let hit = try #require(search["result"]?["structuredContent"]?["value"]?.arrayValue?.first)
        #expect(hit["tool"] == "fake__echo" && hit["active"] == nil)
        let activate = try await ask(server, 3, "tools/call", ["name": "ergon_activate", "arguments": ["apps": ["fake"]]], meta: modern())
        let value = try #require(activate["result"]?["structuredContent"]?["value"])
        #expect(value["tools"] == ["fake__echo"] && value["active"] == [])
        let descriptor = try #require(value["descriptors"]?.arrayValue?.first)
        #expect(descriptor["name"] == "fake__echo" && descriptor["inputSchema"]?["required"] == ["text"])
        #expect(names(try await ask(server, 4, "tools/list", meta: modern())) == three)
        #expect(box.all.isEmpty, "no list_changed")
        // Called by name, it runs.
        let call = try await ask(server, 5, "tools/call", ["name": "fake__echo", "arguments": ["text": "ok"]], meta: modern())
        #expect(call["result"]?["structuredContent"]?["value"] == "ok")
        #expect(names(try await ask(server, 6, "tools/list", meta: modern())) == three)
        await cleanUp(server)
    }

    /// The path a user's client takes on 2026-07-28 with lazy exposure: search, activate, a read
    /// in each of two apps, then a write refused because the user paused that app. Model-free;
    /// the 2025-11-25 path runs through the real `ergon` in ErgonClientTests.
    @Test func searchActivateReadInTwoAppsAndAPausedWrite() async throws {
        try install("notes")
        try install("timer")
        try catalog.store.allow("notes", writes: true)
        try catalog.store.allow("timer", only: ["echo"])
        let server = server(exposure: .lazy)
        func call(_ id: Int64, _ name: String, _ arguments: JSON) async throws -> JSON {
            try await ask(server, id, "tools/call", ["name": .string(name), "arguments": arguments], meta: modern())
        }
        let hits = try await call(1, "ergon_search", ["query": "echo"])["result"]?["structuredContent"]?["value"]?.arrayValue ?? []
        #expect(Set(hits.compactMap { $0["tool"]?.stringValue }) == ["notes__echo", "timer__echo"])
        #expect(!FileManager.default.fileExists(atPath: folder + "/notes.log"), "searching starts no app")
        let activated = try #require(try await call(2, "ergon_activate", ["apps": ["notes", "timer"]])["result"]?["structuredContent"]?["value"])
        #expect(Set(activated["tools"]?.arrayValue?.compactMap(\.stringValue) ?? []) == ["notes__echo", "notes__save", "timer__echo"])
        #expect(try await call(3, "notes__echo", ["text": "hi"])["result"]?["structuredContent"]?["value"] == "hi")
        #expect(try await call(4, "timer__echo", ["text": "yo"])["result"]?["structuredContent"]?["value"] == "yo")

        #expect(try catalog.store.setPaused(true, app: "notes"))
        let refused = try await call(5, "notes__save", ["text": "x"])
        #expect(refused["error"]?["data"]?["dev.ergon/error"]?["code"] == "app_paused", "\(refused)")
        let notesCalls = ((try? String(contentsOfFile: folder + "/notes.log", encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { try? JSON.parse(String($0)) }.filter { $0["method"] == "tools/call" }.compactMap { $0["params"]?["name"]?.stringValue }
        #expect(notesCalls == ["echo"], "the paused write never reached Notes")
        #expect(try await call(6, "timer__echo", ["text": "ok"])["result"]?["structuredContent"]?["value"] == "ok")
        await cleanUp(server)
    }
}
