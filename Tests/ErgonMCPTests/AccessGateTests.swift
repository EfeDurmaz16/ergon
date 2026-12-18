import Foundation
import Testing

@testable import ErgonMCP

/// The user's switches in `access.json` decide what a connected client can list and call.
@MainActor
struct AccessGateTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-access-gate-\(UUID())")
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private final class Counter: @unchecked Sendable {
        var reads = 0
        var writes = 0
        var asked = 0
    }

    private func server(_ counter: Counter) throws -> MCPServer {
        let actions: [DynamicTool] = [
            DynamicTool(name: "total", description: "Read", arguments: [], effect: .read) { _ in
                counter.reads += 1
                return "42"
            },
            DynamicTool(name: "log", description: "Write", arguments: [], effect: .irreversible) { _ in
                counter.writes += 1
                return "logged"
            },
        ]
        return try MCPServer(
            name: "Timesheet", actions: actions, exposing: ["total"], allowingWrites: ["log"],
            receiptsURL: directory.appending(path: "receipts.jsonl")
        ) { _ in
            counter.asked += 1
            return true
        }
    }

    private func list(_ server: MCPServer) async -> String {
        await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(metadata)}}"#) ?? ""
    }

    private func call(_ server: MCPServer, _ name: String) async -> String {
        await server.handle(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{\#(metadata),"name":"\#(name)","arguments":{}}}"#)
            ?? ""
    }

    @Test func turningAccessOffHidesEveryToolAndRunsNothingOnALiveServer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let server = try server(counter)
        #expect(await list(server).contains(#""name":"total""#))

        // The user flips the switch while the client is connected.
        try AccessSettings(enabled: false).save(to: directory)
        let listed = await list(server)
        #expect(listed.contains(#""tools":[]"#))
        let read = await call(server, "total")
        let write = await call(server, "log")
        #expect(read.contains(#""isError":true"#) && read.contains("AI access is turned off in Timesheet"))
        #expect(write.contains(#""isError":true"#))
        // Its own code, so a client can tell "the user switched this off" from a refused prompt.
        #expect(read.contains(#""code":"access_off""#) && write.contains(#""code":"access_off""#))
        #expect(counter.reads == 0 && counter.writes == 0 && counter.asked == 0)

        try AccessSettings(enabled: true).save(to: directory)
        #expect(await call(server, "total").contains("42"))
        #expect(counter.reads == 1)
    }

    @Test func oneActionTurnedOffIsHiddenAndRefusedWhileTheOthersStillRun() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let server = try server(counter)
        try AccessSettings(disabledActions: ["log"]).save(to: directory)

        let listed = await list(server)
        #expect(listed.contains(#""name":"total""#) && !listed.contains(#""name":"log""#))
        let write = await call(server, "log")
        #expect(write.contains("log is turned off in Timesheet's settings."))
        #expect(counter.writes == 0 && counter.asked == 0)
        #expect(await call(server, "total").contains("42"))
    }

    @Test func settingsThatCannotBeReadTurnEverythingOff() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let server = try server(counter)
        try Data("{not json".utf8).write(to: directory.appending(path: AccessSettings.fileName))

        #expect(await list(server).contains(#""tools":[]"#))
        #expect(await call(server, "total").contains(#""isError":true"#))
        #expect(counter.reads == 0)
    }
}
