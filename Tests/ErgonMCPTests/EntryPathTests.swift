import Foundation
import Testing

@testable import ErgonMCP
import ErgonCore

/// The ways a tool body gets run: the app started with `mcp` over stdio, and the running app over
/// its live socket. On each, a main actor body must be on the main thread (AppKit crashes
/// otherwise), and what the app prints must not land in the protocol stream.
@Suite("Entry paths", .timeLimit(.minutes(1)))
struct EntryPathTests {
    static var fixture: URL {
        Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "ErgonEntryFixture")
    }
    final class Marker {}

    struct Run {
        var output: [String]
        var errors: String
        var status: Int32
    }

    /// Starts the fixture with `arguments`, sends `lines`, closes its input and collects what it wrote.
    static func run(_ arguments: [String], sending lines: [String]) throws -> Run {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ergon-entry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process()
        process.executableURL = fixture
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin", "ERGON_RECEIPTS_DIR": folder.appending(path: "receipts").path,
            "ERGON_CATALOG_DIR": folder.appending(path: "catalog").path, "ERGON_CATALOG_REGISTER": "0",
        ]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        input.fileHandleForWriting.write(Data(lines.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            output: String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init),
            errors: String(decoding: err, as: UTF8.self), status: process.terminationStatus)
    }

    static let call = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"mainThread","arguments":{}}}"#
    static let initialized = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
    static let initialize =
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#

    @Test func overStdioAMainActorBodyRunsOnTheMainThread() throws {
        let run = try Self.run(["mcp"], sending: [Self.initialize, Self.initialized, Self.call])
        let answer = try #require(run.output.last { $0.contains(#""id":2"#) }, "no answer. stderr: \(run.errors)")
        #expect(answer.contains(#""text":"main""#), "\(answer)")
    }

    /// One endless line must not grow the helper process: past the limit it is dropped as it
    /// arrives, the client is told once, and the next line is served.
    @Test func aLineOverTheLimitIsRefusedAndTheNextOneIsServed() throws {
        let long = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"mainThread","arguments":{"pad":""#
            + String(repeating: "A", count: 9 << 20) + #""}}}"#
        let run = try Self.run(["mcp"], sending: [Self.initialize, Self.initialized, long, Self.call])
        let refusal = try #require(run.output.first { $0.contains("-32600") }, "no refusal. stdout: \(run.output.map { $0.prefix(200) })")
        #expect(refusal.contains(#""id":null"#) && refusal.contains("8 MiB"))
        #expect(!run.output.contains { $0.contains(#""id":9"#) }, "the long line was parsed")
        let answer = try #require(run.output.last { $0.contains(#""id":2"#) }, "the line after the long one was not served")
        #expect(answer.contains(#""text":"main""#))
        #expect(run.output.count == 3)
    }

    @Test func whatTheAppPrintsStaysOutOfTheProtocolStream() throws {
        let run = try Self.run(["mcp"], sending: [Self.initialize, Self.initialized, Self.call])
        for line in run.output {
            #expect((try? JSONSerialization.jsonObject(with: Data(line.utf8))) != nil, "not JSON on stdout: \(line)")
        }
        #expect(run.output.count == 2)
        #expect(run.errors.contains("EntryFixture is starting") && run.errors.contains("EntryFixture is inside a tool"))
    }

    @Test func theCheckListingIsNotMixedWithWhatTheAppPrints() throws {
        let run = try Self.run(["mcp", "--check"], sending: [])
        #expect(run.output == ["mainThread\tread"])
        #expect(run.status == 0)
    }

    @MainActor @Test func overTheLiveSocketAMainActorBodyRunsOnTheMainThread() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ergon-entry-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        let tool = DynamicTool.read("mainThread", description: "d") {
            await MainActor.run { Thread.isMainThread ? "main" : "not main" }
        }
        let server = try MCPServer(
            name: "Entry", actions: [tool], exposing: ["mainThread"], receiptsURL: base.appending(path: "r.jsonl"))
        let live = try server.serveOverSocket(named: "Entry", in: base)
        defer { live.stop() }
        let fd = try LiveSocket.connect(to: live.path)
        defer { close(fd) }
        let line = await Task.detached { () -> String? in
            func send(_ text: String) { _ = (text + "\n").withCString { write(fd, $0, strlen($0)) } }
            func read() -> String? {
                var bytes: [UInt8] = [], byte: UInt8 = 0
                while Darwin.read(fd, &byte, 1) == 1 { if byte == 0x0A { return String(decoding: bytes, as: UTF8.self) }; bytes.append(byte) }
                return nil
            }
            send(Self.initialize)
            _ = read()
            send(Self.initialized)
            send(Self.call)
            return read()
        }.value
        #expect(line?.contains(#""text":"main""#) == true, "\(line ?? "nothing")")
    }
}
