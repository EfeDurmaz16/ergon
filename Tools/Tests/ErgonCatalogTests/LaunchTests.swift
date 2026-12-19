import Darwin
import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

/// `allow --writes --launch`, headless: the launcher is a closure that binds a Unix socket, the
/// stand-in for an app opening. No real app is opened and no approval UI is shown.
@Suite("Opening a closed app for a write", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"), .realFoldersUntouched)
struct LaunchTests {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var targets: [LaunchTarget] = []
        private var openSet: Set<String> = []
        private var listener: Int32 = -1
        func record(_ target: LaunchTarget) { lock.withLock { targets.append(target) } }
        var launched: [LaunchTarget] { lock.withLock { targets } }
        var open: Set<String> {
            get { lock.withLock { openSet } }
            set { lock.withLock { openSet = newValue } }
        }
        /// What an Ergon app does when it starts: bind and listen on its live socket.
        func listen(at path: String) throws {
            let fd = try Self.bound(at: path)
            guard Darwin.listen(fd, 4) == 0 else { throw CatalogError("listen failed: \(errno)") }
            lock.withLock { listener = fd }
        }

        /// What a crashed app leaves behind: a socket file nobody listens on. Bound and closed
        /// without `listen`, so even a copy of the descriptor that a child process inherited
        /// cannot accept, unlike a listener closed after it listened.
        static func staleSocket(at path: String) throws {
            Darwin.close(try bound(at: path))
        }

        private static func bound(at path: String) throws -> Int32 {
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            // Close-on-exec, so a child another test spawns does not keep the socket alive.
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0 else {
                Darwin.close(fd)
                throw CatalogError("bind failed: \(errno)")
            }
            return fd
        }

        func close() {
            lock.withLock {
                if listener >= 0 { Darwin.close(listener) }
                listener = -1
            }
        }
    }

    let catalog = TempCatalog()
    let log: URL
    /// Each test gets its own folder, short enough for a socket path, removed by `removeSocket`.
    let socketFolder: String
    let socketPath: String
    let target: LaunchTarget

    init() throws {
        socketFolder = "/tmp/ergon-launch-\(UUID().uuidString.prefix(8))"
        socketPath = socketFolder + "/app.sock"
        try FileManager.default.createDirectory(atPath: socketFolder, withIntermediateDirectories: true)
        log = catalog.root.appending(path: "app.log")
        target = LaunchTarget(bundleID: "dev.ergon.fake", appPath: "/Applications/Fake.app", socket: socketPath)
        try catalog.register(fakeEntry())
    }

    func fakeEntry(bundleID: String? = "dev.ergon.fake", socket: String? = nil) -> AppEntry {
        AppEntry(
            id: "fake", name: "Fake", command: [python, "-I", fixtures.appending(path: "fake_app.py").path, log.path, "mcp"],
            tools: [AppEntry.Tool(name: "echo", effect: .read), AppEntry.Tool(name: "save", effect: .write)],
            bundleID: bundleID, appPath: "/Applications/Fake.app", socket: socket ?? socketPath)
    }

    func server(
        _ recorder: Recorder, timeout: Duration = .seconds(5), opens: Bool = true,
        whileOpening: @escaping @Sendable () throws -> Void = {}
    ) async throws -> CatalogServer {
        let path = socketPath
        let server = CatalogServer(
            store: catalog.store, environment: ["PATH": "/usr/bin:/bin", "FAKE_APP_SOCKET": path], callTimeout: .seconds(10),
            notify: { _ in }, log: { _ in }, openExecutables: { recorder.open },
            launcher: { target in
                recorder.record(target)
                try whileOpening()
                guard opens else { return }
                try recorder.listen(at: path)
                recorder.open = [RunningApps.resolved(python)]
            },
            launchTimeout: timeout)
        _ = try await call(server, 1, "initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "codex-mcp-client", "version": "1"]])
        return server
    }

    func call(_ server: CatalogServer, _ id: Int64, _ method: String, _ params: JSON) async throws -> JSON {
        let line = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params] as JSON
        return try JSON.parse(#require(await server.handle(line.compactText)))
    }

    func tool(_ server: CatalogServer, _ id: Int64, _ name: String, _ arguments: JSON = [:]) async throws -> JSON {
        try #require(try await call(server, id, "tools/call", ["name": .string(name), "arguments": arguments])["result"])
    }

    func appCalls() -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            guard let message = try? JSON.parse(String($0)), message["method"] == "tools/call" else { return nil }
            return message["params"]?["name"]?.stringValue
        }
    }

    func removeSocket() { try? FileManager.default.removeItem(atPath: socketFolder) }

    func cleanUp(_ recorder: Recorder, _ server: CatalogServer) async {
        await server.shutdown()
        recorder.close()
        removeSocket()
        catalog.remove()
    }

    /// The grant is checked again right before the call goes to the app: a pause, a revoke or a
    /// narrower grant while the app was opening wins over the check made before it.
    @Test func aPauseWhileTheAppOpensStopsTheWrite() async throws {
        let store = catalog.store
        for change in ["pause", "deny", "reads only"] {
            try? FileManager.default.removeItem(at: log)
            try store.allow("fake", writes: true, launch: true)
            let recorder = Recorder()
            let server = try await server(recorder, whileOpening: {
                switch change {
                case "pause": try store.setPaused(true, app: "fake")
                case "deny": try store.deny("fake")
                default: try store.allow("fake")
                }
            })
            let reply = try await call(server, 2, "tools/call", ["name": "fake__save", "arguments": ["text": "x"]])
            #expect(recorder.launched.count == 1, "\(change)")
            #expect(reply["error"]?["code"] == -32602, "\(change)")
            #expect(!appCalls().contains("save"), "\(change): nothing reached the app")
            await server.shutdown()
            recorder.close()
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        removeSocket()
        catalog.remove()
    }

    @Test func aWriteToTheClosedAppOpensItThenForwards() async throws {
        try catalog.store.allow("fake", writes: true, launch: true)
        let recorder = Recorder()
        let server = try await server(recorder)
        // A read first starts the app's `mcp` while the app is closed.
        #expect(try await tool(server, 2, "fake__echo", ["text": "hi"])["isError"] == nil)
        let apps = try await tool(server, 3, CatalogServer.appsTool)
        #expect(apps["structuredContent"]?["value"]?[0]?["writesWhenClosed"] == "open")
        #expect(apps["structuredContent"]?["value"]?[0]?["writes"] == ["fake__save"])

        let saved = try await tool(server, 4, "fake__save")
        #expect(saved["isError"] == nil)
        #expect(saved["content"]?[0]?["text"] == "saved")
        #expect(recorder.launched == [target])
        #expect(recorder.launched.first?.openArguments == ["-b", "dev.ergon.fake"])

        // Open now: the next write does not open it again.
        #expect(try await tool(server, 5, "fake__save")["content"]?[0]?["text"] == "saved")
        #expect(recorder.launched.count == 1)
        #expect(appCalls() == ["echo", "save", "save"])
        await cleanUp(recorder, server)
    }

    /// An update of Ergon renames the app's socket (it is named after the executable now). The
    /// same command, bundle and path keep the launch grant, and the catalog waits on the socket
    /// the app registered last. Another executable still drops it.
    @Test func aNewSocketNameAloneKeepsTheLaunchGrant() async throws {
        try catalog.register(fakeEntry(socket: socketFolder + "/Fake.sock"))
        try catalog.store.allow("fake", writes: true, launch: true)
        try catalog.register(fakeEntry())
        let entries = { catalog.store.entries().apps }
        #expect(CatalogPolicy.allowed(entries: entries(), list: try catalog.store.allowList()).first?.launch?.socket == socketPath)
        #expect(CatalogPolicy.status(entries: entries(), list: try catalog.store.allowList()).first?.launchFor == ["*"])
        let report = CatalogReport.make(store: catalog.store, open: [])
        #expect(report.findings.filter { $0.kind == "launch_changed" }.isEmpty)
        #expect(report.apps.first?.grants.first?.opensApp == true)

        let recorder = Recorder()
        let server = try await server(recorder, timeout: .seconds(5))
        let saved = try await tool(server, 2, "fake__save")
        #expect(saved["content"]?[0]?["text"] == "saved", "\(saved)")
        #expect(recorder.launched.map(\.socket) == [socketPath])
        await server.shutdown()

        // Another executable: the grant pins the command, so nothing is served, opening included.
        var moved = fakeEntry()
        moved.command[0] = "/usr/bin/python3-other"
        try catalog.register(moved)
        #expect(CatalogPolicy.allowed(entries: entries(), list: try catalog.store.allowList()).isEmpty)
        #expect(CatalogPolicy.status(entries: entries(), list: try catalog.store.allowList()).first?.launchFor == [])
        recorder.close()
        removeSocket()
        catalog.remove()
    }

    @Test func withoutTheLaunchGrantTheAppsRefusalPassesThrough() async throws {
        try catalog.store.allow("fake", writes: true)
        let recorder = Recorder()
        let server = try await server(recorder)
        let apps = try await tool(server, 2, CatalogServer.appsTool)
        #expect(apps["structuredContent"]?["value"]?[0]?["writesWhenClosed"] == "fail")
        let refused = try await tool(server, 3, "fake__save")
        #expect(refused["isError"] == true)
        // The app's own code and text, unchanged.
        #expect(refused["_meta"]?["dev.ergon/error"]?["code"] == "app_not_running")
        #expect(refused["content"]?[0]?["text"] == "Fake is not running.")
        #expect(recorder.launched.isEmpty)
        await cleanUp(recorder, server)
    }

    @Test func anAppThatNeverBecomesReadyTimesOutAndNothingRuns() async throws {
        try catalog.store.allow("fake", writes: true, launch: true)
        let recorder = Recorder()
        let server = try await server(recorder, timeout: .milliseconds(500), opens: false)
        let result = try await tool(server, 2, "fake__save")
        #expect(result["isError"] == true)
        #expect(result["_meta"]?["dev.ergon/error"]?["code"] == .string(CatalogServer.ErrorCode.launchTimeout))
        #expect(recorder.launched.count == 1)
        #expect(appCalls().isEmpty)
        await cleanUp(recorder, server)
    }

    @Test func readsNeverOpenTheApp() async throws {
        try catalog.store.allow("fake", writes: true, launch: true)
        let recorder = Recorder()
        let server = try await server(recorder)
        #expect(try await tool(server, 2, "fake__echo", ["text": "a"])["content"]?[0]?["text"] == "a")
        #expect(recorder.launched.isEmpty)
        await cleanUp(recorder, server)
    }

    @Test func theLaunchGrantNeedsAWriteAndATargetAndIsPinned() throws {
        defer {
            catalog.remove()
            removeSocket()
        }
        #expect(throws: CatalogError.self) { try catalog.store.allow("fake", launch: true) }
        #expect(try catalog.store.allow("fake", writes: true, launch: true).launch == target)
        let entries = { catalog.store.entries().apps }
        #expect(CatalogPolicy.allowed(entries: entries(), list: try catalog.store.allowList()).first?.launch == target)
        #expect(CatalogPolicy.status(entries: entries(), list: try catalog.store.allowList()).first?.launchFor == ["*"])

        // The app re-registers under another bundle id: reads and writes stay, opening does not.
        try catalog.register(fakeEntry(bundleID: "com.example.other"))
        let app = try #require(CatalogPolicy.allowed(entries: entries(), list: try catalog.store.allowList()).first)
        #expect(app.tools == ["echo": .read, "save": .write])
        #expect(app.launch == nil)

        // No live socket: nothing tells Ergon the app is ready, so --launch is refused.
        var plain = fakeEntry()
        plain.socket = nil
        try catalog.register(plain)
        #expect(throws: CatalogError.self) { try catalog.store.allow("fake", writes: true, launch: true) }
    }

    @Test func theDefaultReadinessCheckConnects() throws {
        let recorder = Recorder()
        defer { removeSocket() }
        #expect(!AppLauncher.socketAccepts(socketPath))
        try recorder.listen(at: socketPath)
        #expect(AppLauncher.socketAccepts(socketPath))
        recorder.close()

        // The app crashed and left its socket file: nothing accepts.
        let stale = socketFolder + "/stale.sock"
        try Recorder.staleSocket(at: stale)
        #expect(FileManager.default.fileExists(atPath: stale))
        #expect(!AppLauncher.socketAccepts(stale))
    }

    /// The exact copy the grant pinned opens. LaunchServices does not resolve a bundle id for an
    /// app under /tmp, and several test builds share one `.ergon-test` id, so `open -b` could
    /// fail or pick another copy. The bundle id is the fallback once the app was moved.
    @Test func theRegisteredCopyOpensByItsPathWhileItIsThere() throws {
        let app = "/tmp/ergon-open-\(UInt32.random(in: 0...UInt32.max))/Fake.app"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: (app as NSString).deletingLastPathComponent) }
        #expect(LaunchTarget(bundleID: "dev.ergon.fake", appPath: app, socket: "/s").openArguments == [app])
        try FileManager.default.removeItem(atPath: app)
        #expect(LaunchTarget(bundleID: "dev.ergon.fake", appPath: app, socket: "/s").openArguments == ["-b", "dev.ergon.fake"])
        #expect(LaunchTarget(bundleID: nil, appPath: app, socket: "/s").openArguments == [app])
    }

    /// A sandboxed app listens in its container, `~/Library/Containers/<bundle id>/Data/tmp`,
    /// which is often longer than the 104 bytes of `sun_path`.
    @Test func aSocketPathLongerThanSunPathIsProbed() throws {
        let directory = "/tmp/ergon-long-\(UInt32.random(in: 0...UInt32.max))/" + String(repeating: "c", count: 90)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: (directory as NSString).deletingLastPathComponent) }
        let recorder = Recorder()
        defer { recorder.close() }
        let before = FileManager.default.currentDirectoryPath
        #expect(FileManager.default.changeCurrentDirectoryPath(directory))
        try recorder.listen(at: "App.sock")
        #expect(FileManager.default.changeCurrentDirectoryPath(before))
        #expect(AppLauncher.socketAccepts(directory + "/App.sock"))
        #expect(FileManager.default.currentDirectoryPath == before)
    }
}
