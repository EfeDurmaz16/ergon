import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// What the catalog does when an app is updated, moved, copied, deleted or restarted, when a file
/// is damaged, and when grants change at the same time. Headless: the app is `fake_app.py` behind a
/// small shell script that stands in for the app's binary, in a per-test folder under /tmp.
/// docs/local-catalog.md, "What you see when...", lists the same cases.
@Suite("Catalog lifecycle", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct LifecycleTests {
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
    /// Short, so a socket path inside it fits the 104-byte limit.
    let folder = "/tmp/ergon-lc-\(UUID().uuidString.prefix(8))"
    let log: URL
    let state: String

    init() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        state = folder + "/state"
        try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
        log = catalog.root.appending(path: "app.log")
    }

    func cleanUp(_ servers: CatalogServer...) async {
        for server in servers { await server.shutdown() }
        catalog.remove()
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// The app's binary: a script that runs the fake app. `version` changes its bytes, so writing
    /// it again is an update in place.
    @discardableResult
    func installBinary(at name: String = "Fake", version: Int = 1) throws -> String {
        let path = folder + "/" + name
        let script = "#!/bin/sh\n# version \(version)\nexec \(python) -I '\(fixtures.appending(path: "fake_app.py").path)' \"$@\"\n"
        try Data(script.utf8).write(to: URL(filePath: path), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func entry(binary: String, echo: Effect = .read, socket: String? = nil) -> AppEntry {
        AppEntry(
            id: "fake", name: "Fake", command: [binary, log.path, "mcp"],
            tools: [AppEntry.Tool(name: "echo", effect: echo), AppEntry.Tool(name: "save", effect: .write)],
            bundleID: socket == nil ? nil : "dev.ergon.fake", socket: socket)
    }

    func server(_ box: Box = Box(), client: String = "codex-mcp-client") async throws -> CatalogServer {
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin", "FAKE_APP_STATE": state], callTimeout: .seconds(10),
            notify: { box.add($0) }, log: { _ in }, openExecutables: { box.open }, launcher: { _ in },
            launchTimeout: .milliseconds(200))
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

    func echo(_ server: CatalogServer, _ id: Int64, _ text: String = "hi") async throws -> JSON {
        try await request(server, id, "tools/call", ["name": "fake__echo", "arguments": ["text": .string(text)]])
    }

    func apps(_ server: CatalogServer, _ id: Int64) async throws -> JSON {
        try await request(server, id, "tools/call", ["name": .string(CatalogServer.appsTool), "arguments": [:]])
    }

    func names(_ reply: JSON) -> [String] {
        (reply["result"]?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.filter { $0 != CatalogServer.appsTool }
    }

    /// The `_meta` code of a failed result, or the `error.data` code of a refusal.
    func code(_ reply: JSON) -> String? {
        reply["result"]?["_meta"]?["dev.ergon/error"]?["code"]?.stringValue
            ?? reply["error"]?["data"]?["dev.ergon/error"]?["code"]?.stringValue
    }

    func received(_ method: String) -> [JSON] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            guard let message = try? JSON.parse(String($0)), message["method"] == .string(method) else { return nil }
            return message
        }
    }

    func status() throws -> AppStatus {
        try #require(CatalogPolicy.status(entries: catalog.store.entries().apps, list: catalog.store.allowList()).first)
    }

    func listText() throws -> String {
        let (apps, _) = catalog.store.entries()
        let list = try catalog.store.allowList()
        return catalogListText(
            store: catalog.store, statuses: CatalogPolicy.status(entries: apps, list: list), open: [],
            unregisteredGrants: CatalogPolicy.unregisteredGrants(entries: apps, list: list))
    }

    // MARK: 1. Updated in place, or moved

    /// Same path, new bytes: the grant still applies, and the old server process is not reused,
    /// because it runs the old version's code.
    @Test func anAppUpdatedInPlaceKeepsItsGrantAndRestartsItsServer() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        let server = try await server()
        #expect(try await echo(server, 2)["result"]?["structuredContent"]?["value"] == "hi")
        #expect(try await echo(server, 3)["result"] != nil)
        #expect(received("initialize").count == 1)

        try installBinary(version: 2)
        #expect(try await echo(server, 4)["result"]?["structuredContent"]?["value"] == "hi")
        #expect(received("initialize").count == 2)
        #expect(try status().state == .allowed)
        await cleanUp(server)
    }

    /// Paused: the grant is kept, the app's tools and page leave this client's lists, a call says
    /// `app_paused` without starting the app, other clients keep it, and resuming restores it.
    @Test func aPausedGrantServesNothingAndResumeRestoresIt() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake", client: "codex")
        try catalog.store.allow("fake", client: "cursor")
        let box = Box()
        let codex = try await server(box)
        let cursor = try await server(client: "cursor")
        #expect(names(try await request(codex, 2, "tools/list")) == ["fake__echo"])

        #expect(try catalog.store.setPaused(true, app: "fake", client: "codex"))
        #expect(try !catalog.store.setPaused(true, app: "fake", client: "codex"))
        #expect(throws: CatalogError.self) { try catalog.store.setPaused(true, app: "fake", client: "claude-code") }
        #expect(names(try await request(codex, 3, "tools/list")) == [])
        #expect(code(try await echo(codex, 4)) == CatalogServer.ErrorCode.appPaused)
        #expect(received("tools/call").isEmpty)
        #expect(names(try await request(cursor, 2, "tools/list")) == ["fake__echo"])
        #expect(try status().pausedFor == ["codex"])
        #expect(try status().tools.first { $0.name == "echo" }?.allowedFor == ["codex", "cursor"])
        #expect(try listText().contains("paused for: codex"))

        #expect(try catalog.store.setPaused(false, app: "fake", client: "codex"))
        #expect(try await echo(codex, 5)["result"]?["structuredContent"]?["value"] == "hi")
        await cleanUp(codex, cursor)
    }

    /// Moved: the app registers from its new place, and the grant for the old path stops applying.
    @Test func aMovedAppLosesItsGrantAndTheListSaysWhere() async throws {
        let old = try installBinary(at: "Old")
        try catalog.register(entry(binary: old))
        try catalog.store.allow("fake")
        let new = try installBinary(at: "New")
        try catalog.register(entry(binary: new))

        let app = try status()
        #expect(app.state == .commandChanged)
        #expect(app.staleCommands == [[old, log.path, "mcp"]])
        let text = try listText()
        #expect(text.contains("registered from another place, not allowed until you run `ergon catalog accept fake`"))
        #expect(text.contains("\tallowed before as: \(old) \(log.path) mcp"))

        let server = try await server()
        #expect(names(try await request(server, 2, "tools/list")) == [])
        let refused = try await echo(server, 3)
        #expect(code(refused) == CatalogServer.ErrorCode.commandChanged)
        #expect(refused["error"]?["message"]?.stringValue?.contains("ergon catalog accept fake") == true)
        #expect(received("tools/call").isEmpty)

        try catalog.store.allow("fake")
        #expect(try await echo(server, 4)["result"]?["structuredContent"]?["value"] == "hi")
        await cleanUp(server)
    }

    // MARK: 2. Two copies

    /// One id has one entry file, so the copy that registered last is the one the catalog sees.
    /// A grant pins one copy; the other copy registering hides the app and the list shows both paths.
    @Test func ofTwoCopiesTheLastToRegisterIsSeenAndOnlyTheAllowedOneIsServed() async throws {
        let first = try installBinary(at: "First")
        let second = try installBinary(at: "Second")
        try catalog.register(entry(binary: first))
        try catalog.store.allow("fake")
        try catalog.register(entry(binary: second))
        #expect(catalog.store.entries().apps.map(\.command[0]) == [second])
        #expect(try status().state == .commandChanged)
        #expect(try status().staleCommands == [[first, log.path, "mcp"]])

        // The allowed copy launches again: it registers again, and its grant applies again.
        try catalog.register(entry(binary: first))
        #expect(try status().state == .allowed)
        #expect(try status().staleCommands.isEmpty)

        // Allowing the other copy moves the grant to it: never both at once for one client.
        try catalog.register(entry(binary: second))
        try catalog.store.allow("fake")
        try catalog.register(entry(binary: first))
        #expect(try status().state == .commandChanged)
        #expect(try status().staleCommands == [[second, log.path, "mcp"]])
        await cleanUp()
    }

    // MARK: 3. Deleted while allowed

    @Test func aDeletedAppKeepsItsGrantVisiblyAndCallsSayItIsMissing() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        try FileManager.default.removeItem(atPath: binary)

        #expect(try status().installed == false)
        #expect(try listText().contains("allowed, missing (moved or deleted; open it again to register, or `ergon catalog deny fake`)"))
        let server = try await server()
        #expect(names(try await request(server, 2, "tools/list")) == [])
        #expect(try await apps(server, 3)["result"]?["structuredContent"]?["value"]?[0]?["installed"] == false)
        let missing = try await echo(server, 4)
        #expect(missing["result"]?["isError"] == true)
        #expect(code(missing) == CatalogServer.ErrorCode.appMissing)
        #expect(!FileManager.default.fileExists(atPath: log.path))

        // The entry goes too, as when the user removes the app's files: the grant stays, listed.
        try FileManager.default.removeItem(at: catalog.root.appending(path: "apps/fake.json"))
        let list = try catalog.store.allowList()
        #expect(CatalogPolicy.unregisteredGrants(entries: catalog.store.entries().apps, list: list) == ["fake"])
        #expect(try listText().contains("Allowed but not registered: fake."))
        #expect(code(try await echo(server, 5)) == CatalogServer.ErrorCode.unknownTool)
        #expect(try catalog.store.deny("fake"))
        #expect(try catalog.store.allowList() == AllowList())
        await cleanUp(server)
    }

    // MARK: 4. Stale or damaged files

    @Test func damagedEntryFilesAreSkippedOneByOne() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        let apps = catalog.root.appending(path: "apps")
        let good = try JSONEncoder().encode(entry(binary: binary))
        func put(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: apps.appending(path: name)) }
        try Data(good.prefix(good.count / 2)).write(to: apps.appending(path: "truncated.json"))
        try put("empty.json", "")
        try put("future.json", #"{"format":2,"id":"future","name":"F","command":["/bin/sh"],"sdk":"","tools":[]}"#)
        try put("badeffect.json", #"{"format":1,"id":"badeffect","name":"B","command":["/bin/sh"],"sdk":"","tools":[{"name":"x","effect":"execute","description":""}]}"#)
        try put("notes.txt", "not an entry")
        try FileManager.default.createDirectory(at: apps.appending(path: "folder.json"), withIntermediateDirectories: true)

        let (registered, problems) = catalog.store.entries()
        #expect(registered.map(\.id) == ["fake"])
        #expect(problems.count == 5)
        #expect(problems.contains("future.json: format 2 is not supported, ignored."))
        let server = try await server()
        #expect(names(try await request(server, 2, "tools/list")) == ["fake__echo"])
        #expect(try await echo(server, 3)["result"]?["structuredContent"]?["value"] == "hi")
        await cleanUp(server)
    }

    /// The allowlist is the one file the whole catalog depends on, so a damaged one fails closed,
    /// and every surface says so with one code until it is fixed.
    @Test func aDamagedAllowlistServesNothingSaysWhyAndRecovers() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        let server = try await server()
        #expect(try await echo(server, 2)["result"] != nil)

        let file = catalog.root.appending(path: "allowed.json")
        let saved = try Data(contentsOf: file)
        for damaged in [Data(saved.prefix(10)), Data(#"{"format":2,"apps":{}}"#.utf8)] {
            try damaged.write(to: file)
            #expect(throws: CatalogError.self) { try catalog.store.allowList() }
            #expect(throws: CatalogError.self) { try catalog.store.allow("fake") }
            #expect(names(try await request(server, 3, "tools/list")) == [])
            let listed = try await apps(server, 4)
            #expect(listed["result"]?["isError"] == true)
            #expect(code(listed) == CatalogServer.ErrorCode.allowlistUnreadable)
            #expect(code(try await echo(server, 5)) == CatalogServer.ErrorCode.allowlistUnreadable)
        }
        try saved.write(to: file)
        #expect(try await echo(server, 6)["result"]?["structuredContent"]?["value"] == "hi")
        await cleanUp(server)
    }

    // MARK: 5. Grants changed at the same time

    /// Many `allow` and `deny` runs at once, each with its own store value and its own file
    /// descriptor, as separate processes would have. Every change survives and every read parses.
    @Test func concurrentAllowAndDenyLoseNothingAndNeverTearTheFile() throws {
        defer { catalog.remove() }
        try catalog.register(entry(binary: "/bin/sh"))
        let removed = (0..<8).map { "old-\($0)" }
        for client in removed { try catalog.store.allow("fake", client: client) }
        let added = (0..<24).map { "new-\($0)" }
        let root = catalog.root
        let failures = Box()
        DispatchQueue.concurrentPerform(iterations: added.count + removed.count + 8) { index in
            let store = CatalogStore(directory: root)
            do {
                if index < added.count {
                    try store.allow("fake", client: added[index])
                } else if index < added.count + removed.count {
                    guard try store.deny("fake", client: removed[index - added.count]) else {
                        throw CatalogError("deny found nothing")
                    }
                } else {
                    for _ in 0..<20 { _ = try store.allowList() }
                }
            } catch {
                failures.add("\(index): \(error)")
            }
        }
        #expect(failures.notifications == [])
        let list = try catalog.store.allowList()
        #expect(Set(list.clients.keys) == Set(added))
        #expect(list.clients.values.allSatisfy { $0["fake"]?.tools == ["echo": .read] })
    }

    // MARK: 6. App and catalog lifetimes

    @Test func anAppThatQuitsMidSessionFailsClearlyAndRecovers() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        let server = try await server()
        #expect(try await echo(server, 2)["result"] != nil)

        FileManager.default.createFile(atPath: state + "/crash", contents: nil)
        let failed = try await echo(server, 3)
        #expect(failed["result"]?["isError"] == true)
        #expect(code(failed) == CatalogServer.ErrorCode.appUnreachable)

        try FileManager.default.removeItem(atPath: state + "/crash")
        #expect(try await echo(server, 4)["result"]?["structuredContent"]?["value"] == "hi")
        #expect(received("initialize").count == 2)

        // The catalog restarts: nothing is kept but the files, so the new one serves at once.
        await server.shutdown()
        let again = try await self.server()
        #expect(try await echo(again, 5)["result"]?["structuredContent"]?["value"] == "hi")
        await cleanUp(again)
    }

    /// The app restarts with another socket: its server process is replaced and the client told,
    /// and a launch grant keeps opening the app: the same command, bundle and path are the same
    /// app, and the catalog waits on the new socket.
    @Test func anAppThatRestartsWithANewSocketIsPickedUp() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary, socket: folder + "/a.sock"))
        try catalog.store.allow("fake", writes: true, launch: true)
        let box = Box()
        let server = try await server(box)
        #expect(try await apps(server, 2)["result"]?["structuredContent"]?["value"]?[0]?["writesWhenClosed"] == "open")
        #expect(try await echo(server, 3)["result"] != nil)

        try catalog.register(entry(binary: binary, socket: folder + "/b.sock"))
        await server.checkForChanges()
        #expect(box.notifications == [
            #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/resources/list_changed"}"#,
        ])
        #expect(try await apps(server, 4)["result"]?["structuredContent"]?["value"]?[0]?["writesWhenClosed"] == "open")
        #expect(try await echo(server, 5)["result"] != nil)
        #expect(received("initialize").count == 2)
        await cleanUp(server)
    }

    // MARK: 7. A read that becomes a write

    /// The rule: a grant pins each tool's effect. A tool that changes effect, either way, is not
    /// served until the user allows it again, and `allow` without `--writes` does not allow a write.
    @Test func aToolThatBecomesAWriteNeedsANewGrant() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        try catalog.register(entry(binary: binary, echo: .write))

        let tool = try #require(try status().tools.first { $0.name == "echo" })
        #expect(tool.allowedFor.isEmpty)
        #expect(tool.effectChangedFor == ["*"])
        #expect(try listText().contains("\techo\twrite\t-; was allowed as a read for any client, now a write: allow it again"))

        let server = try await server()
        #expect(names(try await request(server, 2, "tools/list")) == [])
        #expect(code(try await echo(server, 3)) == CatalogServer.ErrorCode.effectChanged)

        #expect(throws: CatalogError.self) { try catalog.store.allow("fake") }  // Reads only: nothing left.
        try catalog.store.allow("fake", writes: true)
        #expect(try status().tools.first { $0.name == "echo" }?.allowedFor == ["*"])
        await cleanUp(server)
    }

    /// The binary changed before the app registered again: the entry still says read, the app's
    /// own list says write. The catalog believes the app, refuses, and nothing runs.
    @Test func aWriteHiddenBehindAnOldRegistrationIsRefused() async throws {
        let binary = try installBinary()
        try catalog.register(entry(binary: binary))
        try catalog.store.allow("fake")
        FileManager.default.createFile(atPath: state + "/echo-write", contents: nil)
        let server = try await server()
        #expect(names(try await request(server, 2, "tools/list")) == [])
        #expect(code(try await echo(server, 3)) == CatalogServer.ErrorCode.effectChanged)
        #expect(received("tools/call").isEmpty)
        await cleanUp(server)
    }
}
