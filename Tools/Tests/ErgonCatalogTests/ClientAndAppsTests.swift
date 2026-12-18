import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let python = "/usr/bin/python3"
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

private func entry(_ id: String, command: [String] = ["/Apps/X", "mcp"], tools: [(String, Effect)]) -> AppEntry {
    AppEntry(id: id, name: id.capitalized, command: command, tools: tools.map { AppEntry.Tool(name: $0.0, effect: $0.1) })
}

@Suite("Naming contract")
struct NamingContractTests {
    @Test func appIDsAreKebabCaseUpTo32Characters() {
        #expect(CatalogName.isValidAppID(String(repeating: "a", count: 32)))
        #expect(!CatalogName.isValidAppID(String(repeating: "a", count: 33)))
        for bad in ["", "-a", "a-", "a--b", "A", "a_b", "1a", "a.b", "a b"] { #expect(!CatalogName.isValidAppID(bad), "\(bad)") }
        for good in ["a", "timesheet", "maccy-testing", "app-1-password", "a1-b2"] { #expect(CatalogName.isValidAppID(good)) }
        #expect(CatalogName.separator == "__")
        #expect(CatalogName.maxLength == 64)
        // The catalog's own tool can never be an app tool name.
        #expect(CatalogName.parse(CatalogServer.appsTool) == nil)
    }
}

@Suite("Per-client grants", .realFoldersUntouched)
struct ClientGrantTests {
    @Test func clientKeysFoldAndMatchByPrefix() {
        #expect(ClientKey.fold("Codex MCP Client") == "codex-mcp-client")
        #expect(ClientKey.matches(key: "codex", clientName: "codex-mcp-client"))
        #expect(ClientKey.matches(key: "codex", clientName: "Codex"))
        #expect(!ClientKey.matches(key: "codex", clientName: "codexish"))
        #expect(!ClientKey.matches(key: "claude", clientName: "codex"))
        #expect(ClientKey.isValid("claude-code") && !ClientKey.isValid("Claude") && !ClientKey.isValid(""))
    }

    @Test func aClientGrantIsSeenOnlyByThatClient() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        let store = catalog.store
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read), ("logTime", .write)]))
        try store.allow("timesheet", writes: true, client: "codex")
        func visible(_ client: String?) throws -> [[String: Effect]] {
            CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList(), client: client).map(\.tools)
        }
        #expect(try visible("codex-mcp-client") == [["hoursLogged": .read, "logTime": .write]])
        #expect(try visible("claude-ai") == [])
        #expect(try visible(nil) == [])

        // An every-client grant applies to the others; the client grant still wins for codex.
        try store.allow("timesheet")
        #expect(try visible("claude-ai") == [["hoursLogged": .read]])
        #expect(try visible("codex") == [["hoursLogged": .read, "logTime": .write]])
        let status = CatalogPolicy.status(entries: store.entries().apps, list: try store.allowList())[0]
        #expect(status.tools.map(\.allowedFor) == [["*", "codex"], ["codex"]])

        #expect(try store.deny("timesheet", client: "codex"))
        #expect(try visible("codex") == [["hoursLogged": .read]])
        #expect(throws: CatalogError.self) { try store.allow("timesheet", client: "Not Valid") }
    }

    @Test func anAllowlistWithoutClientsStillReads() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        try FileManager.default.createDirectory(at: catalog.root, withIntermediateDirectories: true)
        try Data(#"{"format":1,"apps":{"x":{"command":["/a"],"tools":{"t":"read"}}}}"#.utf8)
            .write(to: catalog.root.appending(path: "allowed.json"))
        let list = try catalog.store.allowList()
        #expect(list.apps["x"]?.tools == ["t": .read])
        #expect(list.clients.isEmpty)
    }

    @Test func deniedEverywhereRemovesClientGrantsToo() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read)]))
        try catalog.store.allow("timesheet", client: "codex")
        try catalog.store.allow("timesheet")
        #expect(try catalog.store.deny("timesheet"))
        #expect(try catalog.store.allowList() == AllowList())
    }
}

@Suite("Apps tool, open apps and plain servers", .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct AppsToolTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Set<String> = []
        private var lines: [String] = []
        var open: Set<String> {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var notifications: [String] { lock.withLock { lines } }
    }

    let catalog = TempCatalog()
    let log: URL
    let script = fixtures.appending(path: "fake_app.py").path

    init() throws {
        log = catalog.root.appending(path: "app.log")
        try catalog.register(
            entry("fake", command: [python, "-I", script, log.path, "mcp"], tools: [("echo", .read), ("save", .write)]))
    }

    func request(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: JSON = [:]) async throws -> JSON {
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params] as JSON
        return try JSON.parse(#require(await server.handle(line.compactText)))
    }

    func server(_ box: Box, client: String = "codex-mcp-client") async throws -> CatalogServer {
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin"], callTimeout: .seconds(10),
            notify: { box.add($0) }, log: { _ in }, openExecutables: { box.open })
        _ = try await request(
            server, 1, "initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": .string(client), "version": "1"]])
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return server
    }

    func initializeCount() -> Int {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.contains(#""method": "initialize""#) }.count
    }

    @Test func appsToolListsVisibleAppsWithoutStartingThem() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake", writes: true, client: "codex")
        let box = Box()
        box.open = [RunningApps.resolved(python)]
        let codex = try await server(box)
        let list = try await request(codex, 2, "tools/list")
        #expect(list["result"]?["tools"]?.arrayValue?.first?["name"] == .string(CatalogServer.appsTool))
        let apps = try await request(codex, 3, "tools/call", ["name": .string(CatalogServer.appsTool), "arguments": [:]])
        #expect(apps["result"]?["structuredContent"]?["value"] == [["id": "fake", "name": "Fake", "tools": 2, "running": true, "writes": ["fake__save"], "writesWhenClosed": "run", "installed": true]])

        // Another client sees no apps: the grant is for codex.
        let claude = try await server(Box(), client: "claude-ai")
        let none = try await request(claude, 2, "tools/call", ["name": .string(CatalogServer.appsTool), "arguments": [:]])
        #expect(none["result"]?["structuredContent"]?["value"] == [])
        await codex.shutdown()
        await claude.shutdown()
    }

    @Test func openingOrQuittingAnAppRestartsItsProcessAndNotifies() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake")
        let box = Box()
        let server = try await server(box)
        _ = try await request(server, 2, "tools/call", ["name": "fake__echo", "arguments": ["text": "a"]])
        #expect(initializeCount() == 1)
        await server.checkForChanges()
        #expect(box.notifications.isEmpty)

        box.open = [RunningApps.resolved(python)]  // The app opened.
        await server.checkForChanges()
        #expect(box.notifications == [
            #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/resources/list_changed"}"#,
        ])
        _ = try await request(server, 3, "tools/call", ["name": "fake__echo", "arguments": ["text": "b"]])
        #expect(initializeCount() == 2)

        box.open = []  // It quit.
        await server.checkForChanges()
        #expect(box.notifications.count == 4)
        await server.shutdown()
    }

    @Test func aPlainStdioServerCanBeRegistered() async throws {
        defer { catalog.remove() }
        let registered = try await catalog.store.registerServer(
            id: "plain", command: [python, "-I", script, log.path], environment: ["PATH": "/usr/bin:/bin"])
        #expect(registered.name == "fake")
        #expect(registered.tools.map(\.name) == ["echo", "extra", "save"])
        #expect(registered.tools.map(\.effect) == [.read, .read, .write])
        #expect(catalog.store.entries().apps.map(\.id) == ["fake", "plain"])
        await #expect(throws: CatalogError.self) {
            try await catalog.store.registerServer(id: "Bad_ID", command: [python], environment: [:])
        }
    }

    @Test func listJSONFollowsTheDocumentedShape() throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake", client: "codex")
        let statuses = CatalogPolicy.status(entries: catalog.store.entries().apps, list: try catalog.store.allowList())
        let text = try catalogListJSON(store: catalog.store, statuses: statuses, open: [], problems: ["p"])
        let document = try JSON.parse(text)
        #expect(Set(document.objectValue!.keys) == ["format", "catalog", "apps", "problems", "unregisteredGrants"])
        let app = try #require(document["apps"]?[0])
        #expect(Set(app.objectValue!.keys) == ["id", "name", "command", "sdk", "state", "running", "bundleID", "appPath", "socket", "launchFor", "pausedFor", "installed", "staleCommands", "tools"])
        #expect(app["state"] == "allowed")
        #expect(app["running"] == false)
        let tool = try #require(app["tools"]?[0])
        #expect(Set(tool.objectValue!.keys) == ["name", "exposedName", "effect", "description", "allowedFor", "effectChangedFor"])
        #expect(tool["exposedName"] == "fake__echo")
        #expect(tool["allowedFor"] == ["codex"])
        #expect(app["tools"]?[1]?["allowedFor"] == [])
    }
}

