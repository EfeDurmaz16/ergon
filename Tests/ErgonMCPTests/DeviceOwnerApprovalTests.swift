@testable import ErgonMCP
import Foundation
import Testing

/// Headless: the owner check is injected, so no system prompt ever appears.
@MainActor
struct DeviceOwnerApprovalTests {
    private let log = FileManager.default.temporaryDirectory.appending(path: "ergon-owner-\(UUID())/log.jsonl")
    private let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    @MainActor private final class Record {
        var runs = 0
        var asked: [String] = []
    }

    private func server(_ record: Record, strong: Bool, hostApproves: Bool, ownerAnswers: Bool) throws -> MCPServer {
        let base = DynamicTool(
            name: "pay", description: "Pay", arguments: [], effect: .irreversible,
            preview: { _ in ActionPreview(title: "Pay 10 EUR", detail: "") },
            run: { _ in await MainActor.run { record.runs += 1 }; return "paid" })
        return try MCPServer(
            name: "Test", actions: [strong ? base.requiringDeviceOwner() : base], exposing: [], allowingWrites: ["pay"],
            receiptsURL: log,
            deviceOwner: DeviceOwnerCheck { reason in
                record.asked.append(reason)
                return ownerAnswers
            },
            confirmWrite: { _ in hostApproves })
    }

    private func pay(_ server: MCPServer) async -> String {
        await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),"name":"pay","arguments":{}}}"#) ?? ""
    }

    @Test func aStrongWriteRunsOnlyWhenTheHostAndTheOwnerBothSayYes() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let record = Record()
        let refused = await pay(try server(record, strong: true, hostApproves: true, ownerAnswers: false))
        #expect(refused.contains("isError") && record.runs == 0)
        #expect(record.asked.count == 1 && record.asked[0].contains("Pay 10 EUR"))
        try? FileManager.default.removeItem(at: log.deletingLastPathComponent())
        let approved = await pay(try server(record, strong: true, hostApproves: true, ownerAnswers: true))
        #expect(approved.contains("paid") && record.runs == 1)
    }

    @Test func theOwnerIsNotAskedWhenTheHostDeniesOrTheToolDoesNotNeedIt() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let record = Record()
        _ = await pay(try server(record, strong: true, hostApproves: false, ownerAnswers: true))
        #expect(record.asked.isEmpty && record.runs == 0)
        try? FileManager.default.removeItem(at: log.deletingLastPathComponent())
        _ = await pay(try server(record, strong: false, hostApproves: true, ownerAnswers: false))
        #expect(record.asked.isEmpty && record.runs == 1)
    }

    @Test func aStrongWriteIsAdvertisedAsSuch() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let server = try server(Record(), strong: true, hostApproves: true, ownerAnswers: true)
        let list = await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#) ?? ""
        #expect(list.contains("Touch ID or the account password"))
    }
}

/// The real check must never reach the system prompt from a test run.
@MainActor
struct DeviceOwnerDefaultTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_UI_TESTS"] != "1"))
    func theDefaultCheckDeniesWithoutAskingInsideATestRun() async {
        // Checked first, so a wrong detection fails here and never reaches the system prompt.
        guard DeviceOwnerCheck.isTestRun else {
            Issue.record("the test run was not detected")
            return
        }
        let start = ContinuousClock.now
        let answer = await DeviceOwnerCheck.localAuthentication.confirm("test")
        #expect(!answer)
        #expect(start.duration(to: .now) < .milliseconds(500))
    }
}
