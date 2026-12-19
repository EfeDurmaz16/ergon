import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// A temporary catalog directory with helpers to register apps as the app itself would.
struct TempCatalog {
    let root = FileManager.default.temporaryDirectory.appending(path: "ergon-catalog-test-\(UUID())")
    var store: CatalogStore { CatalogStore(directory: root) }

    func register(_ entry: AppEntry) throws {
        let apps = root.appending(path: "apps")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: apps.appending(path: entry.id + ".json"))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func entry(_ id: String, command: [String] = ["/Apps/X", "mcp"], tools: [(String, Effect)]) -> AppEntry {
    AppEntry(id: id, name: id.capitalized, command: command, tools: tools.map { AppEntry.Tool(name: $0.0, effect: $0.1) })
}

@Suite("Catalog names")
struct NameTests {
    @Test func roundTrips() {
        #expect(CatalogName.compose(app: "timesheet", tool: "hoursLogged") == "timesheet__hoursLogged")
        #expect(CatalogName.parse("timesheet__hoursLogged")! == ("timesheet", "hoursLogged"))
        // A tool name may itself contain `__`: the first one separates.
        #expect(CatalogName.parse("maccy-testing__get__item")! == ("maccy-testing", "get__item"))
    }

    @Test func rejectsAmbiguousOrInvalid() {
        #expect(CatalogName.compose(app: "my_app", tool: "x") == nil)
        #expect(CatalogName.compose(app: "App", tool: "x") == nil)
        #expect(CatalogName.compose(app: "app", tool: "bad name") == nil)
        #expect(CatalogName.compose(app: "app", tool: String(repeating: "x", count: 70)) == nil)
        #expect(CatalogName.parse("hoursLogged") == nil)
        #expect(CatalogName.parse("__hoursLogged") == nil)
        #expect(CatalogName.parse("timesheet__") == nil)
    }
}

@Suite("Registry and allowlist", .realFoldersUntouched)
struct StoreTests {
    /// A sandboxed app may not write the shared catalog, so `ergon catalog register` writes the
    /// entry the app prints. An app built with an older Ergon prints its own "Registered" line.
    @Test func anEntryTheAppPrintedIsWrittenAsPrinted() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        let printed = Data(#"{"command":["/Apps/S.app/Contents/MacOS/S","mcp"],"format":1,"id":"sandboxed","name":"Sandboxed","sdk":"0.1.0","socket":"/Users/u/Library/Containers/x/Data/tmp/ergon-501/Sandboxed.sock","tools":[{"description":"","effect":"read","name":"reversed"}]}"#.utf8 + [0x0A])
        let binary = "/Apps/S.app/Contents/MacOS/S"
        let entry = try #require(try catalog.store.registerPrinted(printed, binary: binary))
        #expect(entry.id == "sandboxed" && entry.tools.map(\.name) == ["reversed"])
        #expect(try Data(contentsOf: catalog.root.appending(path: "apps/sandboxed.json")) == printed)
        #expect(catalog.store.entries().apps.map(\.id) == ["sandboxed"])
        #expect(try catalog.store.registerPrinted(Data("Registered sandboxed in /x\nreversed\tread\n".utf8), binary: binary) == nil)
        #expect(throws: CatalogError.self) {
            try catalog.store.registerPrinted(Data(#"{"command":[],"format":1,"id":"../x","name":"X","sdk":"","tools":[]}"#.utf8), binary: binary)
        }
    }

    @Test func readsRegisteredAppsAndSkipsBadFiles() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read)]))
        try Data("not json".utf8).write(to: catalog.root.appending(path: "apps/broken.json"))
        var mismatched = entry("maccy", tools: [("get", .read)])
        mismatched.id = "other"
        try JSONEncoder().encode(mismatched).write(to: catalog.root.appending(path: "apps/maccy.json"))
        let relative = entry("relative", command: ["Timesheet", "mcp"], tools: [("x", .read)])
        try catalog.register(relative)
        let (apps, problems) = catalog.store.entries()
        #expect(apps.map(\.id) == ["timesheet"])
        #expect(problems.count == 3)
    }

    @Test func newAppsAreDeniedUntilAllowed() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read), ("logTime", .write)]))
        let store = catalog.store
        #expect(CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList()).isEmpty)
        #expect(CatalogPolicy.status(entries: store.entries().apps, list: try store.allowList())[0].state == .notAllowed)

        // Reads only by default.
        let grant = try store.allow("timesheet")
        #expect(grant.tools == ["hoursLogged": .read])
        var allowed = CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList())
        #expect(allowed.map(\.tools) == [["hoursLogged": .read]])

        try store.allow("timesheet", writes: true)
        allowed = CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList())
        #expect(allowed.map(\.tools) == [["hoursLogged": .read, "logTime": .write]])

        #expect(try store.deny("timesheet"))
        #expect(try !store.deny("timesheet"))
        #expect(CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList()).isEmpty)
        #expect(throws: CatalogError.self) { try store.allow("nobody") }
        #expect(throws: CatalogError.self) { try store.allow("timesheet", only: ["missing"]) }
    }

    @Test func aChangedRegistrationLosesOrNarrowsItsGrant() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        let store = catalog.store
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read)]))
        try store.allow("timesheet")

        // A new tool appears: the old one stays allowed, the new one is hidden.
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read), ("projects", .read)]))
        var allowed = CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList())
        #expect(allowed.map(\.tools) == [["hoursLogged": .read]])
        let status = CatalogPolicy.status(entries: store.entries().apps, list: try store.allowList())[0]
        #expect(status.tools.map(\.allowedFor) == [["*"], []])

        // A read turning into a write is hidden.
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .write)]))
        #expect(CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList()).isEmpty)

        // Another command (a moved or replaced binary) voids the grant.
        try catalog.register(entry("timesheet", command: ["/Elsewhere/X", "mcp"], tools: [("hoursLogged", .read)]))
        allowed = CatalogPolicy.allowed(entries: store.entries().apps, list: try store.allowList())
        #expect(allowed.isEmpty)
        #expect(CatalogPolicy.status(entries: store.entries().apps, list: try store.allowList())[0].state == .commandChanged)
    }

    @Test func aDamagedAllowlistAllowsNothing() throws {
        let catalog = TempCatalog()
        defer { catalog.remove() }
        try catalog.register(entry("timesheet", tools: [("hoursLogged", .read)]))
        try Data("{".utf8).write(to: catalog.root.appending(path: "allowed.json"))
        #expect(throws: CatalogError.self) { try catalog.store.allowList() }
    }
}

@Suite("Aggregator forwarding", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct ServerTests {
    final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    let catalog = TempCatalog()
    let log: URL

    init() throws {
        log = catalog.root.appending(path: "app.log")
        try catalog.register(
            entry(
                "fake", command: [python, "-I", fixtures.appending(path: "fake_app.py").path, log.path, "mcp"],
                tools: [("echo", .read), ("save", .write), ("extra", .read)]))
    }

    func request(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: JSON = [:]) async throws -> JSON {
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params] as JSON
        let reply = await server.handle(line.compactText)
        return try JSON.parse(#require(reply))
    }

    func started(_ sink: Sink = Sink()) async throws -> CatalogServer {
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin"], callTimeout: .seconds(10),
            notify: { sink.add($0) }, log: { _ in })
        let reply = try await request(server, 1, "initialize", ["protocolVersion": "2025-11-25", "capabilities": [:]])
        #expect(reply["result"]?["capabilities"]?["tools"]?["listChanged"] == .bool(true))
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return server
    }

    func names(_ reply: JSON) -> [String] {
        // The catalog's own ergon_apps tool is always listed first.
        (reply["result"]?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.filter { $0 != CatalogServer.appsTool }
    }

    @Test func listsNothingAndStartsNothingUntilAllowed() async throws {
        defer { catalog.remove() }
        let server = try await started()
        #expect(names(try await request(server, 2, "tools/list")) == [])
        let call = try await request(server, 3, "tools/call", ["name": "fake__echo", "arguments": ["text": "hi"]])
        #expect(call["error"]?["message"] == "Unknown tool")
        #expect(!FileManager.default.fileExists(atPath: log.path))
        await server.shutdown()
    }

    @Test func forwardsAllowedToolsUnchanged() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake", writes: true, only: ["echo", "save"])
        let server = try await started()
        let list = try await request(server, 2, "tools/list")
        #expect(names(list) == ["fake__echo", "fake__save"])
        #expect(list["result"]?["tools"]?[1]?["description"] == "[Fake] Echo text")

        let echo = try await request(server, 3, "tools/call", ["name": "fake__echo", "arguments": ["text": "hi"]])
        #expect(echo["result"]?["structuredContent"]?["value"] == "hi")
        // The app's own policy decides; the aggregator relays its refusal as is.
        let long = try await request(server, 4, "tools/call", ["name": "fake__echo", "arguments": ["text": "toolong"]])
        #expect(long["result"]?["isError"] == .bool(true))
        #expect(long["result"]?["content"]?[0]?["text"] == "text is too long")
        let write = try await request(server, 5, "tools/call", ["name": "fake__save", "arguments": [:]])
        #expect(write["result"]?["content"]?[0]?["text"] == "Write denied by host.")
        // Not allowed, though the app serves it.
        let extra = try await request(server, 6, "tools/call", ["name": "fake__extra", "arguments": [:]])
        #expect(extra["error"]?["message"] == "Unknown tool")

        // The app received the original names and arguments.
        let received = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { try JSON.parse(String($0)) }
        let calls = received.filter { $0["method"] == "tools/call" }.map { $0["params"]! }
        #expect(calls == [
            ["name": "echo", "arguments": ["text": "hi"]], ["name": "echo", "arguments": ["text": "toolong"]],
            ["name": "save", "arguments": [:]],
        ])
        // One process for the session.
        #expect(received.filter { $0["method"] == "initialize" }.count == 1)
        await server.shutdown()
    }

    /// A client's own name for one write has to reach the app, or the app treats a keyed retry as
    /// a plain call. Nothing else in the client's `_meta` is the app's business.
    @Test func aClientKeyReachesTheAppAndNothingElseDoes() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake", writes: true, only: ["save"])
        let server = try await started()
        _ = try await request(
            server, 2, "tools/call",
            ["name": "fake__save", "arguments": [:], "_meta": ["dev.ergon/idempotencyKey": "op-7", "progressToken": "p1"]])
        _ = try await request(server, 3, "tools/call", ["name": "fake__save", "arguments": [:]])
        // A turn's correlation id reaches the app too, so its receipts carry it.
        _ = try await request(
            server, 4, "tools/call",
            ["name": "fake__save", "arguments": [:], "_meta": ["dev.ergon/correlationId": "turn-1", "other": "x"]])
        let received = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { try JSON.parse(String($0)) }
        let calls = received.filter { $0["method"] == "tools/call" }.map { $0["params"]! }
        #expect(calls == [
            ["name": "save", "arguments": [:], "_meta": ["dev.ergon/idempotencyKey": "op-7"]],
            ["name": "save", "arguments": [:]],
            ["name": "save", "arguments": [:], "_meta": ["dev.ergon/correlationId": "turn-1"]],
        ])
        // This client gave no name, so the app is told only that the catalog is asking.
        #expect(received.first { $0["method"] == "initialize" }?["params"]?["clientInfo"]?["name"] == "Ergon catalog")
        await server.shutdown()
    }

    /// The app's approval prompt and receipts name the asking client, so the name must survive the catalog.
    @Test func theAppLearnsWhichClientIsBehindTheCatalog() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake", writes: true, only: ["save"])
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin"], callTimeout: .seconds(10), notify: { _ in }, log: { _ in })
        _ = try await request(
            server, 1, "initialize",
            ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": .string("Codex" + String(repeating: "x", count: 60)), "version": "1"]])
        _ = try await request(server, 2, "tools/call", ["name": "fake__save", "arguments": [:]])
        let received = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { try JSON.parse(String($0)) }
        let hello = try #require(received.first { $0["method"] == "initialize" })
        // Cut so the whole name fits the 40 characters the prompt shows.
        #expect(hello["params"]?["clientInfo"]?["name"] == "Codexxxxxxxxxxxxxxxx via Ergon catalog")
        await server.shutdown()
    }

    @Test func aNameOfInvisibleCharactersDoesNotHideTheClient() {
        // Cleaned before it is cut, so padding cannot push the visible part out.
        let padding = String(repeating: "\u{200B}", count: 20) + String(repeating: " ", count: 5)
        #expect(CatalogServer.relayedName(padding + "Codex") == "Codex via Ergon catalog")
        #expect(CatalogServer.relayedName("Co\u{0007}d\u{202E}ex\n") == "Codex via Ergon catalog")
        // Nothing visible is the same as no name.
        #expect(CatalogServer.relayedName(padding) == "Ergon catalog")
        #expect(CatalogServer.relayedName(" \t ") == "Ergon catalog")
        #expect(CatalogServer.relayedName(nil) == "Ergon catalog")
    }

    @Test func denyTakesEffectAndNotifies() async throws {
        defer { catalog.remove() }
        try catalog.store.allow("fake")
        let sink = Sink()
        let server = try await started(sink)
        #expect(names(try await request(server, 2, "tools/list")) == ["fake__echo", "fake__extra"])
        try catalog.store.deny("fake")
        // Checked on the call itself, before any notification is processed.
        let call = try await request(server, 3, "tools/call", ["name": "fake__echo", "arguments": ["text": "hi"]])
        #expect(call["error"]?["message"] == "Unknown tool")
        await server.checkForChanges()
        #expect(sink.all == [
            #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/resources/list_changed"}"#,
        ])
        await server.checkForChanges()
        #expect(sink.all.count == 2)
        #expect(names(try await request(server, 4, "tools/list")) == [])
        await server.shutdown()
    }

    @Test func aBrokenAppIsLeftOutAndReported() async throws {
        defer { catalog.remove() }
        try catalog.register(entry("gone", command: ["/nonexistent/App", "mcp"], tools: [("x", .read)]))
        try catalog.store.allow("gone")
        try catalog.store.allow("fake")
        let server = try await started()
        #expect(names(try await request(server, 2, "tools/list")) == ["fake__echo", "fake__extra"])
        let call = try await request(server, 3, "tools/call", ["name": "gone__x", "arguments": [:]])
        #expect(call["result"]?["isError"] == .bool(true))
        await server.shutdown()
    }
}

extension JSON {
    subscript(index: Int) -> JSON? {
        guard let items = arrayValue, items.indices.contains(index) else { return nil }
        return items[index]
    }
}
