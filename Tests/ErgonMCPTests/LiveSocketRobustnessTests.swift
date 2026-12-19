#if canImport(Darwin)
import Darwin
@testable import ErgonMCP
import Foundation
import Testing

/// Broken, slow and greedy peers on the app's socket. One of them must never cost the app its
/// memory, its main thread or its other clients.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct LiveSocketRobustnessTests {
    // sun_path is 104 bytes, so stay out of the long per-user temporary directory.
    private let base = URL(filePath: "/tmp/ergon-robust-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private nonisolated static let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#

    @MainActor private final class Host {
        var writes = 0
    }

    private func live(_ host: Host = Host()) throws -> LiveSocketServer {
        let actions: [DynamicTool] = [
            DynamicTool(
                name: "lookup", description: "Echo",
                arguments: [SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))],
                effect: .read, run: { $0.string("text") ?? "" }),
            DynamicTool(
                name: "save", description: "Write", arguments: [], effect: .irreversible,
                run: { _ in
                    await MainActor.run { host.writes += 1 }
                    return "saved"
                }),
        ]
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try MCPServer(
            name: "Test", actions: actions, exposing: ["lookup"], allowingWrites: ["save"],
            receiptsURL: base.appending(path: "receipts.jsonl")
        ) { _ in false }.serveOverSocket(named: "Test", in: base)
    }

    private func until(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "\(what)")
    }

    /// Blocking socket calls run on a thread of their own. On Swift's shared pool, which has one
    /// thread per core, a few blocked reads leave nothing to run the rest of the tests.
    private nonisolated static func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        Task.detached {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: work()) }
            }
        }
    }

    private nonisolated static func send(_ fd: Int32, _ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return LiveSocket.writeAll(fd, bytes, bytes.count)
    }

    /// One line, or nil when the other end closes first or nothing comes for `seconds`.
    private nonisolated static func line(_ fd: Int32, seconds: Int = 5) -> String? {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var line: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 1)
        while read(fd, &chunk, 1) == 1 {
            if chunk[0] == 0x0A { return String(decoding: line, as: UTF8.self) }
            line.append(chunk[0])
        }
        return nil
    }

    /// A healthy second client gets its answer now.
    private func anotherClientIsServed(_ live: LiveSocketServer) async throws {
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let answer = await Self.offPool { () -> String? in
            _ = Self.send(fd, #"{"jsonrpc":"2.0","id":"other","method":"ping"}"# + "\n")
            return Self.line(fd)
        }.value
        #expect(answer?.contains(#""id":"other""#) == true)
    }

    @Test func aClientThatSendsWithoutReadingIsHeldBackNotBuffered() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        // About 5 MB of requests, and about as much in answers, from a client that reads nothing.
        let total = 120_000
        let block = String(repeating: Self.ping + "\n", count: 1000)
        let sent = Counter()
        let writer = Self.offPool {
            for _ in 0..<(total / 1000) {
                guard Self.send(fd, block) else { return }
                sent.add(1000)
            }
        }
        // The app stops taking input once answers stop leaving, so the sender stalls.
        var last = -1
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            let now = sent.value
            if now == last { break }
            last = now
        }
        #expect(sent.value < total, "the app took all \(total) requests into memory while none of the answers were read")
        try await anotherClientIsServed(live)

        // Once the client reads, every request is answered, in order, and none is lost.
        let answered = await Self.offPool { () -> Int in
            var count = 0
            while count < total, let answer = Self.line(fd, seconds: 20), answer.contains(#""result":{}"#) { count += 1 }
            return count
        }.value
        await writer.value
        #expect(answered == total)
    }

    @Test func aLineThatNeverEndsIsCutOffAndOthersAreServed() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let megabyte = String(repeating: "x", count: 1 << 20)
        let closed = await Self.offPool { () -> Bool in
            // 9 MiB with no newline is past the 8 MiB a line may have.
            for _ in 0..<9 where !Self.send(fd, megabyte) { return true }
            return Self.line(fd) == nil
        }.value
        #expect(closed, "the connection should be closed, with no answer")
        try await until("the slot is free again") { !live.hasClient }
        try await anotherClientIsServed(live)
    }

    @Test func aLargeRequestUnderTheLimitIsAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let text = String(repeating: "a", count: 4 << 20)
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let request = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{\#(meta),"name":"lookup","arguments":{"text":"\#(text)"}}}"# + "\n"
        let answer = await Self.offPool { () -> String? in
            // Send from another thread: the answer is as large as the request, and both ends block.
            let sender = Thread { _ = Self.send(fd, request) }
            sender.start()
            return Self.line(fd, seconds: 20)
        }.value
        #expect(answer?.utf8.count ?? 0 > 4 << 20)
        #expect(answer?.hasPrefix(#"{"id":7,"#) == true)
    }

    @Test func bytesThatAreNotTextGetParseErrorsAndTheConnectionStaysUp() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let answers = await Self.offPool { () -> [String?] in
            var random = SystemRandomNumberGenerator()
            for _ in 0..<50 {
                var bytes = (0..<200).map { _ in UInt8.random(in: 0...255, using: &random) }.filter { $0 != 0x0A }
                bytes.append(0x0A)
                guard LiveSocket.writeAll(fd, bytes, bytes.count) else { return [] }
            }
            _ = Self.send(fd, "\r\n\n\r\n")
            _ = Self.send(fd, Self.ping + "\r\n")
            return (0..<54).map { _ in Self.line(fd) }
        }.value
        #expect(answers.count == 54)
        #expect(answers.dropLast().allSatisfy { $0?.contains(#""code":-32700"#) == true })
        // A CRLF client is answered like any other.
        #expect(answers.last??.contains(#""result":{}"#) == true)
    }

    @Test func aRequestSentOneByteAtATimeIsAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let answer = await Self.offPool { () -> String? in
            for byte in Array((Self.ping + "\n").utf8) {
                guard LiveSocket.writeAll(fd, [byte], 1) else { return nil }
                usleep(2000)
            }
            return Self.line(fd)
        }.value
        #expect(answer?.contains(#""result":{}"#) == true)
        // While a second, half-sent request sits there, the app still serves others.
        _ = await Self.offPool { Self.send(fd, #"{"jsonrpc":"2.0","id":2,"#) }.value
        try await anotherClientIsServed(live)
    }

    @Test func aClientThatLeavesMidRequestOrMidAnswerFreesItsSlot() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let live = try live(host)
        defer { live.stop() }
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let save = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{\#(meta),"name":"save","arguments":{}}}"#
        let endings: [@Sendable (Int32) -> Void] = [
            { close($0) },
            { _ = Self.send($0, #"{"jsonrpc":"2.0","id":1,"meth"#); close($0) },
            { _ = Self.send($0, String(repeating: Self.ping + "\n", count: 100)); close($0) },
            { _ = Self.send($0, save); close($0) },
            { _ = Self.send($0, save + "\n"); shutdown($0, SHUT_WR); _ = Self.line($0); close($0) },
            { shutdown($0, SHUT_WR); usleep(20_000); close($0) },
            { shutdown($0, SHUT_RD); _ = Self.send($0, Self.ping + "\n"); usleep(20_000); close($0) },
            // A reset instead of a close. The app must not die of SIGPIPE answering it.
            { var linger = linger(l_onoff: 1, l_linger: 0)
              setsockopt($0, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<linger>.size))
              _ = Self.send($0, Self.ping + "\n"); close($0) },
        ]
        for round in 0..<40 {
            let fd = try LiveSocket.connect(to: live.path)
            let end = endings[round % endings.count]
            await Self.offPool { end(fd) }.value
        }
        try await until("every slot is free") { live.clientCount == 0 }
        try await anotherClientIsServed(live)
        #expect(host.writes == 0)
    }

    @Test func clientsPastTheLimitAreRefusedAndASlotFreedIsUsable() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        var open: [Int32] = []
        defer { for fd in open { close(fd) } }
        for _ in 0..<live.maximumClients { open.append(try LiveSocket.connect(to: live.path)) }
        try await until("eight are connected") { live.clientCount == live.maximumClients }
        // Twenty more at once: each is told why, with its own request id, and none takes a slot.
        let extras = try (0..<20).map { _ in try LiveSocket.connect(to: live.path) }
        let refusals = await withTaskGroup(of: String?.self) { group in
            for (index, fd) in extras.enumerated() {
                group.addTask {
                    await Self.offPool {
                        defer { close(fd) }
                        _ = Self.send(fd, #"{"jsonrpc":"2.0","id":\#(100 + index),"method":"ping"}"# + "\n")
                        return Self.line(fd)
                    }.value
                }
            }
            var all: [String?] = []
            for await refusal in group { all.append(refusal) }
            return all
        }
        #expect(refusals.count == 20)
        #expect(refusals.allSatisfy { $0?.contains(#""code":-32001"#) == true && $0?.contains("its limit") == true })
        #expect(Set(refusals.compactMap { $0 }).count == 20, "each refusal carries its own id")
        #expect(live.clientCount == live.maximumClients)
        // The eight are still served, all at once.
        let answers = await withTaskGroup(of: Bool.self) { group in
            for fd in open {
                group.addTask {
                    await Self.offPool {
                        _ = Self.send(fd, Self.ping + "\n")
                        return Self.line(fd)?.contains(#""result":{}"#) == true
                    }.value
                }
            }
            var all: [Bool] = []
            for await answer in group { all.append(answer) }
            return all
        }
        #expect(answers == Array(repeating: true, count: live.maximumClients))
        close(open.removeLast())
        try await until("one slot is free") { live.clientCount == live.maximumClients - 1 }
        try await anotherClientIsServed(live)
    }

    @Test func aClientPastTheLimitThatSendsNothingDoesNotHoldTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        live.maximumClients = 1
        let first = try LiveSocket.connect(to: live.path)
        defer { close(first) }
        try await until("one is connected") { live.clientCount == 1 }
        // Silent extras, and one that sends garbage without end. The app's main thread never waits on them.
        let silent = try (0..<5).map { _ in try LiveSocket.connect(to: live.path) }
        defer { for fd in silent { close(fd) } }
        let noisy = try LiveSocket.connect(to: live.path)
        defer { close(noisy) }
        let flood = Self.offPool { _ = Self.send(noisy, String(repeating: "x", count: 1 << 20)) }
        let answer = await Self.offPool { () -> String? in
            _ = Self.send(first, Self.ping + "\n")
            return Self.line(first, seconds: 1)
        }.value
        #expect(answer?.contains(#""result":{}"#) == true)
        // Each is refused on its own within the two seconds the refusal waits.
        let refused = await Self.offPool { silent.map { Self.line($0, seconds: 4) } }.value
        #expect(refused.allSatisfy { $0?.contains(#""id":null"#) == true })
        await flood.value
    }
    /// The app's own work can fill the process's shared queue, and a small machine has few
    /// threads for it. Telling a client why it is refused must not wait for that queue.
    @Test func aRefusalDoesNotWaitForTheSharedQueue() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try live()
        defer { live.stop() }
        live.maximumClients = 1
        let first = try LiveSocket.connect(to: live.path)
        defer { close(first) }
        try await until("one is connected") { live.clientCount == 1 }
        // Fill the shared queue with work that does not finish.
        let gate = DispatchSemaphore(value: 0)
        let jobs = 200
        for _ in 0..<jobs { DispatchQueue.global().async { gate.wait() } }
        defer { for _ in 0..<jobs { gate.signal() } }
        let extra = try LiveSocket.connect(to: live.path)
        defer { close(extra) }
        let refusal = await Self.offPool { () -> String? in
            _ = Self.send(extra, #"{"jsonrpc":"2.0","id":"late","method":"ping"}"# + "\n")
            return Self.line(extra, seconds: 5)
        }.value
        #expect(refusal?.contains(#""id":"late""#) == true && refusal?.contains("its limit") == true, "\(refusal ?? "no answer")")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add(_ n: Int) { lock.withLock { count += n } }
    var value: Int { lock.withLock { count } }
}
#endif
