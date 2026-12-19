@testable import ErgonCore
import ErgonMCP
import Foundation
import Testing

/// What a receipt says about undo: whether an approved write left a step to take back, the
/// step's name, and the line written when the person takes it back. Headless.
@MainActor
struct ReceiptUndoTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-undo-\(UUID())")
    private var log: URL { directory.appending(path: "log.jsonl") }

    private struct Boom: Error {}

    private func server(approve: Bool = true) throws -> MCPServer {
        func write(_ name: String, _ body: @escaping @Sendable () throws -> Void) -> DynamicTool {
            DynamicTool.approvalRequired(name, description: name, inputs: [], preview: { _ in ActionPreview(title: name, detail: "") }) { _ in
                try body()
                return "done"
            }.repeatable()
        }
        return try MCPServer(
            name: "Ledger",
            actions: [
                write("rename") { ReceiptUndo.recorder?.record(.registered, name: "Rename\n\u{202E} Sheet " + String(repeating: "x", count: 200)) },
                write("send") { ReceiptUndo.recorder?.record(.nothing, name: "ignored") },
                write("quiet") {},
                write("broken") {
                    ReceiptUndo.recorder?.record(.registered, name: "Never happened")
                    throw Boom()
                },
            ], exposing: [], allowingWrites: ["rename", "send", "quiet", "broken"], receiptsURL: log, confirmWrite: { _ in approve })
    }

    private func call(_ server: MCPServer, _ name: String) async {
        _ = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"\#(name)","arguments":{}}}"#)
    }

    private func lines() throws -> [[String: JSONValue]] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            if case .object(let line)? = JSONValue(jsonString: String($0)) { return line }
            return nil
        }
    }

    private func terminal(_ tool: String) throws -> [String: JSONValue] {
        try #require(try lines().last { $0["toolName"] == .string(tool) && $0["outcome"] != .object(["pending": .object([:])]) })
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @Test func anApprovedWriteThatRanSaysWhetherItCanBeUndone() async throws {
        defer { cleanup() }
        let server = try server()
        for name in ["rename", "send", "quiet", "broken"] { await call(server, name) }

        let rename = try terminal("rename")
        #expect(rename["undo"] == .string("registered"))
        // One line of visible text, capped: the name goes on a row in the history.
        let name = try #require(rename["undoName"]?.stringValue)
        #expect(name.hasPrefix("Rename Sheet xxx") && name.count == 80)
        let send = try terminal("send")
        #expect(send["undo"] == .string("nothing") && send["undoName"] == nil)
        // Not known is left out, and so is anything a write claimed before it failed.
        #expect(try terminal("quiet")["undo"] == nil)
        let broken = try terminal("broken")
        #expect(broken["undo"] == nil && broken["undoName"] == nil)
        // Only the terminal receipt of the write carries it.
        #expect(try lines().filter { $0["undo"] != nil }.count == 2)
        #expect(ReceiptStore.verifyChain(at: log))
    }

    /// The app keeps its undo handle with the recorder; the recorder learns the receipt's id
    /// only when the write ended well.
    @Test func theRecorderLearnsTheReceiptIdOfAWriteThatRan() async throws {
        defer { cleanup() }
        final class Seen: @unchecked Sendable { var recorders: [String: ReceiptUndo.Recorder] = [:] }
        let seen = Seen()
        func write(_ name: String, fails: Bool) -> DynamicTool {
            DynamicTool.approvalRequired(name, description: name, inputs: [], preview: { _ in ActionPreview(title: name, detail: "") }) { _ in
                seen.recorders[name] = ReceiptUndo.recorder
                #expect(ReceiptUndo.recorder?.receiptID == nil)
                if fails { throw Boom() }
                return "done"
            }
        }
        let server = try MCPServer(
            name: "Ledger", actions: [write("good", fails: false), write("bad", fails: true)], exposing: [], allowingWrites: ["good", "bad"],
            receiptsURL: log, confirmWrite: { _ in true })
        await call(server, "good")
        await call(server, "bad")
        let text = try #require(try terminal("good")["id"]?.stringValue)
        #expect(seen.recorders["good"]?.receiptID == UUID(uuidString: text))
        #expect(seen.recorders["bad"] != nil && seen.recorders["bad"]?.receiptID == nil)
    }

    @Test func nobodyIsToldAboutUndoWhenTheWriteWasDenied() async throws {
        defer { cleanup() }
        let server = try server(approve: false)
        await call(server, "rename")
        #expect(try lines().allSatisfy { $0["undo"] == nil && $0["undoName"] == nil })
    }

    @Test func theUndoFieldsAreSealedIntoTheChain() async throws {
        defer { cleanup() }
        let server = try server()
        await call(server, "rename")
        let text = try String(contentsOf: log, encoding: .utf8)
        try text.replacingOccurrences(of: #""undo":"registered""#, with: #""undo":"nothing""#).write(to: log, atomically: true, encoding: .utf8)
        #expect(!ReceiptStore.verifyChain(at: log))
    }

    @Test func anUndoThePersonDoesIsOneLineLinkedToTheWriteAndAsksNobody() async throws {
        defer { cleanup() }
        var asked = 0
        let server = try MCPServer(
            name: "Ledger",
            actions: [
                DynamicTool.approvalRequired("rename", description: "rename", inputs: [], preview: { _ in ActionPreview(title: "rename", detail: "") }) { _ in
                    ReceiptUndo.recorder?.record(.registered, name: "Rename Sheet")
                    return "done"
                }
            ], exposing: [], allowingWrites: ["rename"], receiptsURL: log,
            confirmWrite: { _ in
                asked += 1
                return true
            })
        await call(server, "rename")
        let write = try terminal("rename")
        let text = try #require(write["id"]?.stringValue)
        let id = try #require(UUID(uuidString: text))

        let undone = try await server.recordUndo(of: id)
        #expect(undone.decision == .undone && undone.undoOf == id && undone.outcome == .success("Rename Sheet"))
        #expect(undone.undo == nil && undone.idempotencyKey == nil)
        let failed = try await server.recordUndo(of: id, failure: "The document was closed.")
        #expect(failed.outcome == .failure("The document was closed.") && failed.undoOf == id)
        #expect(asked == 1)
        // The original write still counts as done: taking it back does not free the same call to run again.
        await call(server, "rename")
        #expect(asked == 1)

        // Only the receipt of a write that ran can be undone.
        await #expect(throws: ErgonError.self) { try await server.recordUndo(of: UUID()) }
        await #expect(throws: ErgonError.self) { try await server.recordUndo(of: undone.id) }
        #expect(ReceiptStore.verifyChain(at: log))
    }

    /// The bytes of a line, fixed here and in the log tool's tests (ErgonLogTests), so the two
    /// readers cannot drift apart: a receipt without the fields has the line it always had.
    @Test func theLineIsWhatTheLogToolReads() throws {
        func line(_ undo: Receipt.Undo?, _ name: String?, of: UUID?) throws -> String {
            let receipt = Receipt(body: .init(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, timestamp: Date(timeIntervalSince1970: 1_767_323_045),
                intent: "", toolName: "rename", argumentsJSON: "{}", idempotencyKey: "k", decision: undo == nil && of != nil ? .undone : .approved,
                outcome: .success("done"), latencyMS: 3, client: nil, undo: undo, undoName: name, undoOf: of,
                prevHash: String(repeating: "0", count: 64)))
            return String(decoding: try Receipt.canonicalEncoder.encode(receipt), as: UTF8.self)
        }
        let plain = try line(nil, nil, of: nil)
        #expect(!plain.contains("undo"))
        #expect(try line(.registered, "Rename Sheet", of: nil) == Self.registeredLine)
        #expect(try line(nil, nil, of: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!) == Self.undoneLine)
    }

    static let registeredLine = ##"{"argumentsJSON":"{}","decision":"approved","hash":"881bc61fa0d5e442f8522123945e2ad0247b9faa787e39fcc788fe941ebfafcb","id":"00000000-0000-4000-8000-000000000001","idempotencyKey":"k","intent":"","latencyMS":3,"outcome":{"success":{"_0":"done"}},"prevHash":"0000000000000000000000000000000000000000000000000000000000000000","timestamp":"2026-01-02T03:04:05Z","toolName":"rename","undo":"registered","undoName":"Rename Sheet"}"##
    static let undoneLine = ##"{"argumentsJSON":"{}","decision":"undone","hash":"64381b2669f52c399aaef3112bacbeae2f2927f9ee18322b87592eca9df29150","id":"00000000-0000-4000-8000-000000000001","idempotencyKey":"k","intent":"","latencyMS":3,"outcome":{"success":{"_0":"done"}},"prevHash":"0000000000000000000000000000000000000000000000000000000000000000","timestamp":"2026-01-02T03:04:05Z","toolName":"rename","undoOf":"00000000-0000-4000-8000-000000000002"}"##
}
