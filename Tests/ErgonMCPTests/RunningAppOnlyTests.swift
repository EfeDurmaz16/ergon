import ErgonCore
import Foundation
import Testing

@testable import ErgonMCP

/// A tool that answers from the running app's memory must not answer from the `mcp` process,
/// which would build its own copy of that state while the app is closed.
@MainActor
@Suite struct RunningAppOnlyTests {
    @MainActor final class Host {
        var ran: [String] = []
        var prompted = false
    }

    private let base = URL.temporaryDirectory.appending(path: "ergon-app-only-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let metadata = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func server(_ host: Host) throws -> MCPServer {
        func tool(_ name: String, _ effect: DynamicTool.Effect) -> DynamicTool {
            DynamicTool(name: name, description: name, arguments: [], effect: effect, run: { _ in
                await MainActor.run { host.ran.append(name) }
                return name + " ran"
            })
        }
        let actions = [
            tool("openTabs", .read).runningAppOnly(),
            tool("savedNotes", .read),
            tool("closeTab", .irreversible).runningAppOnly(),
        ]
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try MCPServer(
            name: "Test", actions: actions, exposing: ["openTabs", "savedNotes"], allowingWrites: ["closeTab"],
            receiptsURL: base.appending(path: "receipts.jsonl"), receiptContent: .digests
        ) { _ in
            host.prompted = true
            return true
        }
    }

    private func call(_ server: MCPServer, _ name: String) async throws -> String {
        try #require(await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(metadata),"name":"\#(name)","arguments":{}}}"#))
    }

    @Test func aReadThatNeedsTheAppIsRefusedWhileTheAppIsClosedAndNeverRuns() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let server = try server(host)
        // What the `mcp` relay sets when nothing answers on the app's socket.
        server.writesUnavailableMessage = "Test is not running. Open Test to approve this write."
        server.appClosedMessage = "Test is not running, and this tool reads what the running app holds. Open Test and try again."

        let list = try #require(await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains(#""name":"openTabs""#), "the tool stays listed, so a client can tell the user to open the app")
        #expect(list.components(separatedBy: #""dev.ergon\/needsApp":true"#).count - 1 == 2, "\(list)")

        let refused = try await call(server, "openTabs")
        #expect(refused.contains(#""isError":true"#))
        #expect(refused.contains(#""code":"app_not_running""#))
        #expect(refused.contains("Open Test and try again."))

        // A read that needs nothing from the running app is still served from this process.
        let served = try await call(server, "savedNotes")
        #expect(served.contains("savedNotes ran") && !served.contains("isError"))

        let write = try await call(server, "closeTab")
        #expect(write.contains(#""code":"app_not_running""#))

        #expect(host.ran == ["savedNotes"])
        #expect(!host.prompted)
        let log = (try? String(contentsOf: base.appending(path: "receipts.jsonl"), encoding: .utf8)) ?? ""
        #expect(!log.contains("openTabs"))
    }

    @Test func theRunningAppServesIt() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let host = Host()
        let server = try server(host)
        let served = try await call(server, "openTabs")
        #expect(served.contains("openTabs ran") && !served.contains("isError"))
        #expect(host.ran == ["openTabs"])
    }

    @Test func theMarkSurvivesTheOtherModifiers() {
        let tool = DynamicTool(name: "a", description: "a", arguments: [], effect: .irreversible, run: { _ in "" })
            .runningAppOnly().repeatable().checked { _ in }
        #expect(tool.needsRunningApp)
    }
}
