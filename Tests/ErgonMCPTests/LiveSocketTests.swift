#if canImport(Darwin)
import Darwin
@testable import ErgonMCP
import Foundation
import Testing

/// The app serves the socket on the main actor. Every blocking client read runs off it.
@MainActor
@Suite(.serialized)
struct LiveSocketTests {
    // sun_path is 104 bytes, so stay out of the long per-user temporary directory.
    private let base = URL(filePath: "/tmp/ergon-live-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    @MainActor private final class Host {
        var executions = 0
        var prompted = false
        var approve = true
        var waitForCancellation = false
        /// The prompt stays open until `release` is set or the asking task is cancelled.
        var hold = false
        var release = false
        var callers: [String?] = []
    }

    private func server(_ host: Host) throws -> MCPServer {
        let actions: [DynamicTool] = [
            DynamicTool(
                name: "lookup", description: "Echo", arguments: [
                    SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))
                ], effect: .read, run: { $0.string("text") ?? "" }),
            DynamicTool(
                name: "save", description: "Write", arguments: [], effect: .irreversible,
                run: { _ in
                    await MainActor.run { host.executions += 1 }
                    return "saved"
                }),
        ]
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try MCPServer(
            name: "Test", actions: actions, exposing: ["lookup"], allowingWrites: ["save"],
            receiptsURL: base.appending(path: "receipts.jsonl"), receiptContent: .digests
        ) { _ in
            host.prompted = true
            host.callers.append(MCPCaller.name)
            if host.hold {
                while !host.release, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                return host.approve && !Task.isCancelled
            }
            guard host.waitForCancellation else { return host.approve }
            // A late click after the client left must still be denied.
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return true
        }
    }

    private func call(_ name: String, id: Int, arguments: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{\#(metadata),"name":"\#(name)","arguments":\#(arguments)}}"#
    }

    private func until(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func receipts() throws -> String {
        try String(contentsOf: base.appending(path: "receipts.jsonl"), encoding: .utf8)
    }

    @Test func relayCarriesRequestsAndResponsesBothWays() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let live = try server(host).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let socket = try LiveSocket.connect(to: live.path)
        // The real relay code, with pipes standing in for the client's stdin and stdout.
        let client = Client()
        let relay = Task.detached {
            try LiveSocket.relay(socket: socket, input: client.toRelay.read, output: client.fromRelay.write)
        }
        await client.send(call("lookup", id: 1, arguments: #"{"text":"hello"}"#))
        let read = try #require(await client.line())
        #expect(read.contains(#""id":1"#) && read.contains(#""text":"hello""#))
        await client.send(call("save", id: 2))
        let write = try #require(await client.line())
        #expect(write.contains(#""id":2"#) && write.contains("saved") && !write.contains("isError"))
        #expect(host.executions == 1)
        client.closeInput()
        try await relay.value
        try await until { !live.hasClient }
        let log = try receipts()
        #expect(log.contains(#""decision":"approved""#) && log.contains(#""decision":"autoRead""#))
    }

    @Test func peersFromAnotherUserAreDropped() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let live = try server(host).serveOverSocket(named: "Test", in: base) { _ in false }
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        let line = await Task.detached { () -> String? in
            Client.send(fd, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
            return Client.readLine(fd)
        }.value
        close(fd)
        #expect(line == nil)
        #expect(!live.hasClient && !host.prompted)

        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        #expect(LiveSocket.peerUID(pair[0]) == getuid())
    }

    @Test func appNotRunningFailsToConnectAndAStaleSocketIsReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let path = try LiveSocket.path(for: "Test", in: base)
        #expect(throws: LiveSocket.Failure.system("connect", ENOENT)) { try LiveSocket.connect(to: path) }

        let host = Host()
        let first = try server(host).serveOverSocket(named: "Test", in: base)
        #expect(throws: LiveSocket.Failure.alreadyServing(path)) {
            try MCPServer(
                name: "Other", actions: [DynamicTool.read("noop", description: "No-op") { "ok" }],
                exposing: ["noop"], receiptsURL: base.appending(path: "other.jsonl")
            ).serveOverSocket(named: "Test", in: base)
        }
        first.stop()
        #expect(throws: LiveSocket.Failure.system("connect", ENOENT)) { try LiveSocket.connect(to: path) }

        // A crashed app leaves its socket file behind. Nobody answers it, and the next launch takes it over.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try LiveSocket.address(path)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(stale)
        #expect(throws: LiveSocket.Failure.system("connect", ECONNREFUSED)) { try LiveSocket.connect(to: path) }
        let second = try MCPServer(
            name: "Other", actions: [DynamicTool.read("noop", description: "No-op") { "ok" }],
            exposing: ["noop"], receiptsURL: base.appending(path: "other.jsonl")
        ).serveOverSocket(named: "Test", in: base)
        defer { second.stop() }
        close(try LiveSocket.connect(to: path))
    }

    /// A sandboxed app's temporary folder is in its container, `~/Library/Containers/<bundle id>/Data/tmp`,
    /// so the socket path is often longer than the 104 bytes `sun_path` holds.
    @Test func aSocketPathLongerThanSunPathIsServedAndReached() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let container = base.appending(path: "Containers/" + String(repeating: "c", count: 80) + "/Data/tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let before = FileManager.default.currentDirectoryPath
        let live = try server(Host()).serveOverSocket(named: "Test", in: container)
        defer { live.stop() }
        #expect(live.path.utf8.count >= LiveSocket.socketPathCapacity)
        let fd = try LiveSocket.connect(to: live.path)
        let lookup = call("lookup", id: 1, arguments: #"{"text":"far"}"#)
        let line = await Task.detached { () -> String? in
            Client.send(fd, lookup)
            return Client.readLine(fd)
        }.value
        close(fd)
        #expect(line?.contains(#""text":"far""#) == true)
        #expect(FileManager.default.currentDirectoryPath == before)
    }

    @Test func unavailableServerFailsEveryCallWithoutRunningIt() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let server = try server(host)
        server.unavailableMessage = "Test is not running. Open it and try again."
        let list = try #require(await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains("lookup") && list.contains("save"))
        for name in ["lookup", "save"] {
            let response = try #require(await server.handle(call(name, id: 1, arguments: name == "lookup" ? #"{"text":"x"}"# : "{}")))
            #expect(response.contains(#""isError":true"#) && response.contains("not running"))
        }
        #expect(host.executions == 0 && !host.prompted)
    }

    @Test func closedAppServesReadsAndRefusesWritesWithAClearMessage() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let server = try server(host)
        server.writesUnavailableMessage = "Test is not running. Open Test to approve this write."
        let list = try #require(await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains(#""name":"lookup""#) && list.contains(#""name":"save""#))
        let read = try #require(await server.handle(call("lookup", id: 1, arguments: #"{"text":"local"}"#)))
        #expect(read.contains("local") && !read.contains("isError"))
        let write = try #require(await server.handle(call("save", id: 2)))
        #expect(write.contains(#""isError":true"#) && write.contains("Open Test to approve this write."))
        #expect(host.executions == 0 && !host.prompted)
        #expect(!((try? receipts()) ?? "").contains("save"))
    }

    @Test func droppedConnectionDuringApprovalDeniesAndNeverRuns() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        host.waitForCancellation = true
        let live = try server(host).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        let request = call("save", id: 7)
        await Task.detached { Client.send(fd, request) }.value
        try await until { host.prompted }
        close(fd)
        try await until { !live.hasClient }
        #expect(host.executions == 0)
        let log = try receipts()
        #expect(log.contains(#""decision":"denied""#) && !log.contains(#""decision":"approved""#))

        // The next client gets a fresh session on the same server.
        host.waitForCancellation = false
        let again = try LiveSocket.connect(to: live.path)
        let response = await Task.detached { () -> String? in
            Client.send(again, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
            return Client.readLine(again)
        }.value
        close(again)
        #expect(response?.contains("2025-11-25") == true)
    }

    @Test func halfClosedClientStillGetsReadsButStartsNoWrite() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let live = try server(host).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        let read = call("lookup", id: 1, arguments: #"{"text":"after-eof"}"#)
        let write = call("save", id: 2)
        let lines = await Task.detached { () -> [String] in
            // A one-shot client: send everything, close its side, then read the answers.
            Client.send(fd, read)
            Client.send(fd, write)
            shutdown(fd, SHUT_WR)
            return [Client.readLine(fd), Client.readLine(fd)].compactMap { $0 }
        }.value
        close(fd)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("after-eof") == true)
        #expect(lines.last?.contains("Write not run") == true && lines.last?.contains("isError") == true)
        #expect(host.executions == 0 && !host.prompted)
    }

    @Test func aClientPastTheLimitIsToldWhyAndGetsItsOwnRequestID() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try server(Host()).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        live.maximumClients = 1
        let first = try LiveSocket.connect(to: live.path)
        defer { close(first) }
        try await until { live.hasClient }
        let second = try LiveSocket.connect(to: live.path)
        defer { close(second) }
        let reply = await Task.detached {
            Client.send(second, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            Client.send(second, #"{"jsonrpc":"2.0","id":"init-7","method":"initialize","params":{}}"#)
            return Client.readLine(second)
        }.value
        let line = try #require(reply)
        #expect(line.contains(#""id":"init-7""#))
        #expect(line.contains("Test is already serving 1 AI client, which is its limit"))
        #expect(live.clientCount == 1)
    }

    private func initialize(_ name: String) -> String {
        #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"\#(name)","version":"1"}}}"#
    }

    private func exchange(_ fd: Int32, _ line: String) async -> String? {
        await Task.detached {
            Client.send(fd, line)
            return Client.readLine(fd)
        }.value
    }

    /// F10: Codex and Claude Desktop are both set up for the same running app.
    @Test func twoClientsAreServedAtOnceEachWithItsOwnHandshake() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try server(Host()).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let alpha = try LiveSocket.connect(to: live.path)
        let beta = try LiveSocket.connect(to: live.path)
        defer { close(alpha); close(beta) }
        try await until { live.clientCount == 2 }
        let hello = try #require(await exchange(alpha, initialize("alpha")))
        #expect(hello.contains("2025-11-25"))
        Client.send(alpha, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        // Beta never initialized. Alpha's handshake must not count for it.
        let legacyList = #"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#
        let early = try #require(await exchange(beta, legacyList))
        #expect(early.contains("-32002"))
        let listed = try #require(await exchange(alpha, legacyList))
        #expect(listed.contains("lookup") && listed.contains("save"))
        // Both keep working, in either order.
        let fromBeta = try #require(await exchange(beta, call("lookup", id: 6, arguments: #"{"text":"b"}"#)))
        let fromAlpha = try #require(await exchange(alpha, call("lookup", id: 7, arguments: #"{"text":"a"}"#)))
        #expect(fromBeta.contains(#""id":6"#) && fromBeta.contains(#""text":"b""#))
        #expect(fromAlpha.contains(#""id":7"#) && fromAlpha.contains(#""text":"a""#))
    }

    @Test func twoClientsWritingAtOnceShareOneLockAndTheWriteRunsOnce() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        host.hold = true
        let live = try server(host).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let alpha = try LiveSocket.connect(to: live.path)
        let beta = try LiveSocket.connect(to: live.path)
        defer { close(alpha); close(beta) }
        _ = await exchange(alpha, initialize("alpha"))
        Client.send(alpha, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        Client.send(alpha, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"save","arguments":{}}}"#)
        try await until { host.prompted }
        // The same write from the other client, while the user still looks at the first prompt.
        // It waits in line and is not shown.
        Client.send(beta, call("save", id: 3))
        try await until { live.server.pendingWrites.waiting == 1 }
        #expect(host.executions == 0 && host.callers == ["alpha"])
        host.release = true
        let saved = try #require(await Task.detached { Client.readLine(alpha) }.value)
        #expect(saved.contains(#""id":2"#) && saved.contains("saved") && !saved.contains("isError"))
        // Its turn comes after the first ran: a duplicate, not a second prompt and not a second run.
        let queued = try #require(await Task.detached { Client.readLine(beta) }.value)
        #expect(queued.contains(#""id":3"#) && queued.contains(#""code":"duplicate""#))
        // Its reads are served as before.
        let read = try #require(await exchange(beta, call("lookup", id: 4, arguments: #"{"text":"still here"}"#)))
        #expect(read.contains("still here"))
        #expect(host.executions == 1 && host.callers == ["alpha"])
    }

    @Test func oneClientLeavingDeniesItsOwnWriteAndLeavesTheOtherServed() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        host.hold = true
        let live = try server(host).serveOverSocket(named: "Test", in: base)
        defer { live.stop() }
        let alpha = try LiveSocket.connect(to: live.path)
        let beta = try LiveSocket.connect(to: live.path)
        defer { close(beta) }
        try await until { live.clientCount == 2 }
        Client.send(alpha, call("save", id: 1))
        try await until { host.prompted }
        close(alpha)
        try await until { live.clientCount == 1 }
        #expect(host.executions == 0)
        #expect(try receipts().contains(#""decision":"denied""#))
        // The other client is untouched, and the lock is free for it.
        host.hold = false
        let saved = try #require(await exchange(beta, call("save", id: 2)))
        #expect(saved.contains("saved") && host.executions == 1)
    }

    @Test func stoppingTheAppDropsEveryClient() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try server(Host()).serveOverSocket(named: "Test", in: base)
        let alpha = try LiveSocket.connect(to: live.path)
        let beta = try LiveSocket.connect(to: live.path)
        defer { close(alpha); close(beta) }
        try await until { live.clientCount == 2 }
        live.stop()
        try await until { live.clientCount == 0 }
        let fds = [alpha, beta]
        let lines = await Task.detached { fds.map { Client.readLine($0) } }.value
        #expect(lines == [nil, nil])
    }
}

/// Pipes for the relay's stdin and stdout, read and written off the main actor.
private final class Client: Sendable {
    struct Pipe: Sendable {
        let read: Int32
        let write: Int32
        init() {
            var fds: [Int32] = [0, 0]
            precondition(pipe(&fds) == 0)
            read = fds[0]
            write = fds[1]
        }
    }

    let toRelay = Pipe()
    let fromRelay = Pipe()

    func send(_ line: String) async {
        let fd = toRelay.write
        await Task.detached { Client.send(fd, line) }.value
    }

    func line() async -> String? {
        let fd = fromRelay.read
        return await Task.detached { Client.readLine(fd) }.value
    }

    func closeInput() { close(toRelay.write) }

    deinit {
        for fd in [toRelay.read, fromRelay.read, fromRelay.write] { close(fd) }
    }

    static func send(_ fd: Int32, _ line: String) {
        let bytes = Array((line + "\n").utf8)
        LiveSocket.writeAll(fd, bytes, bytes.count)
    }

    /// One line, or nil when the other end closes first. Gives up after five seconds.
    static func readLine(_ fd: Int32) -> String? {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            if byte == 0x0A { return String(decoding: line, as: UTF8.self) }
            line.append(byte)
        }
        return nil
    }
}
#endif
