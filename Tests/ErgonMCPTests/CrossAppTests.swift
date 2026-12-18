@testable import ErgonCore
import ErgonMCP
import Foundation
import Testing

/// One client turn that reads from one app and writes to another. Each write is approved by the
/// app that runs it, and every receipt of the turn, in both apps' logs, carries the turn's
/// correlation id. Headless: each approval is decided by the test, so no prompt ever appears.
@MainActor
struct CrossAppTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-crossapp-\(UUID())")
    private let meta = #""io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}"#

    @MainActor private final class Approver {
        var asked: [String] = []
        var approve = true
    }

    private var notesLog: URL { directory.appending(path: "notes/receipts.jsonl") }
    private var tasksLog: URL { directory.appending(path: "tasks/receipts.jsonl") }

    /// Notes reads a note. Tasks adds a task, and asks its own approver.
    private func apps(notes: Approver, tasks: Approver) throws -> (MCPServer, MCPServer) {
        let notesServer = try MCPServer(
            name: "Notes",
            actions: [
                .read("findNote", description: "Find a note", argument: "title") { (title: String) in "Buy milk (\(title))" },
                .approvalRequired(
                    "deleteNote", description: "Delete a note", argument: "title",
                    preview: { ActionPreview(title: "Delete", detail: $0) }, run: { (_: String) in "deleted" }),
            ],
            exposing: ["findNote"], allowingWrites: ["deleteNote"], receiptsURL: notesLog,
            deviceOwner: DeviceOwnerCheck { _ in true },
            confirmWrite: { approval in
                notes.asked.append(approval.toolName)
                return notes.approve
            })
        let tasksServer = try MCPServer(
            name: "Tasks",
            actions: [
                .approvalRequired(
                    "addTask", description: "Add a task", argument: "text",
                    preview: { ActionPreview(title: "Add", detail: $0) }, run: { (text: String) in "added \(text)" })
            ],
            exposing: [], allowingWrites: ["addTask"], receiptsURL: tasksLog,
            deviceOwner: DeviceOwnerCheck { _ in true },
            confirmWrite: { approval in
                tasks.asked.append(approval.toolName)
                return tasks.approve
            })
        return (notesServer, tasksServer)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String, correlation: String?) async -> JSONValue? {
        var fields = meta
        if let correlation { fields += #","dev.ergon/correlationId":"\#(correlation)""# }
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(fields)},"name":"\#(name)","arguments":\#(arguments)}}"#
        return JSONValue(jsonString: await server.handle(line) ?? "")
    }

    /// The value at a path of object keys.
    private func at(_ value: JSONValue?, _ keys: String...) -> JSONValue? {
        keys.reduce(value) { current, key in
            if case .object(let fields)? = current { return fields[key] }
            return nil
        }
    }

    private func receipts(_ url: URL) throws -> [Receipt] {
        try ReceiptStore.loadAndVerify(url: url).receipts
    }

    @Test func aTurnAcrossTwoAppsSharesOneCorrelationIdAndEachAppApprovesItsOwnWrite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let notes = Approver()
        let tasks = Approver()
        let (notesServer, tasksServer) = try apps(notes: notes, tasks: tasks)

        let read = await call(notesServer, "findNote", #"{"title":"groceries"}"#, correlation: "7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58")
        #expect(at(read, "result") != nil && at(read, "result", "isError") == nil)
        let write = await call(tasksServer, "addTask", #"{"text":"Buy milk"}"#, correlation: "7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58")
        #expect(at(write, "result") != nil && at(write, "result", "isError") == nil)
        // Another turn, and a call that names none.
        tasks.approve = false
        _ = await call(tasksServer, "addTask", #"{"text":"later"}"#, correlation: "0b8f2c64-31d7-4e9a-b5c0-6a7e19d4f203")
        _ = await call(notesServer, "findNote", #"{"title":"x"}"#, correlation: nil)

        // Only the app that ran the write asked, once per write.
        #expect(notes.asked == [])
        #expect(tasks.asked == ["addTask", "addTask"])

        let notesReceipts = try receipts(notesLog)
        let tasksReceipts = try receipts(tasksLog)
        #expect(notesReceipts.map { $0.correlation?.id } == ["7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58", nil])
        #expect(notesReceipts.map(\.decision) == [.autoRead, .autoRead])
        // The write's pending marker and its result both carry the turn.
        #expect(tasksReceipts.map { $0.correlation?.id } == ["7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58", "7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58", "0b8f2c64-31d7-4e9a-b5c0-6a7e19d4f203"])
        #expect(tasksReceipts.map(\.decision) == [.approved, .approved, .denied])
        // Each receipt has its own seal and id, and both chains and heads hold.
        #expect(Set((notesReceipts + tasksReceipts).map(\.id)).count == 5)
        #expect(Set(tasksReceipts.compactMap { $0.correlation?.seal }).count == 3)
        #expect(ReceiptStore.verifyChain(at: notesLog) && ReceiptStore.verifyChain(at: tasksLog))
        // A receipt without a correlation has none on its line.
        let lines = try String(contentsOf: notesLog, encoding: .utf8).split(separator: "\n")
        #expect(lines[0].contains(#""correlation":{"#) && !lines[1].contains("correlation"))
    }

    @Test func anInvalidCorrelationIdIsRefusedBeforeAnythingRuns() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let tasks = Approver()
        let (notesServer, tasksServer) = try apps(notes: Approver(), tasks: tasks)
        for bad in ["", String(repeating: "a", count: 129), "two words"] {
            let reply = await call(tasksServer, "addTask", #"{"text":"x"}"#, correlation: bad)
            #expect(at(reply, "error", "code") == .number(-32602))
            let read = await call(notesServer, "findNote", #"{"title":"x"}"#, correlation: bad)
            #expect(at(read, "error", "code") == .number(-32602))
        }
        let number = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(meta),"dev.ergon/correlationId":7},"name":"findNote","arguments":{"title":"x"}}}"#
        let reply = JSONValue(jsonString: await notesServer.handle(number) ?? "")
        #expect(at(reply, "error", "code") == .number(-32602))
        #expect(tasks.asked == [])
        for log in [notesLog, tasksLog] where FileManager.default.fileExists(atPath: log.path) {
            #expect(try receipts(log).isEmpty)
        }
    }

    /// The correlation is outside the hash, so a reader that does not know the field verifies the
    /// chain. It is bound to the line through the receipt id, which is inside the hash, so an edit
    /// of the correlation alone is detected. A rewrite that rebuilds the chain is not, as for any
    /// other field.
    @Test func editingOnlyTheCorrelationIsDetected() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (notesServer, _) = try apps(notes: Approver(), tasks: Approver())
        _ = await call(notesServer, "findNote", #"{"title":"a"}"#, correlation: "turn-1")
        _ = await call(notesServer, "findNote", #"{"title":"b"}"#, correlation: nil)
        let original = try String(contentsOf: notesLog, encoding: .utf8)
        let lines = original.split(separator: "\n").map(String.init)

        // What an older reader sees: the same line without the field. Its hash still holds.
        for line in lines {
            var object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            object.removeValue(forKey: "correlation")
            let stripped = try JSONSerialization.data(withJSONObject: object)
            let receipt = try Receipt.decoder.decode(Receipt.self, from: stripped)
            #expect(receipt.hash == Receipt.computeHash(of: receipt.body))
        }

        func verifies(_ text: String) throws -> Bool {
            try text.write(to: notesLog, atomically: true, encoding: .utf8)
            return (try? ReceiptStore.loadAndVerify(url: notesLog)) != nil
        }
        #expect(try verifies(original))
        let seal = try #require(try receipts(notesLog)[0].correlation?.seal)
        let changed = original.replacingOccurrences(of: #""id":"turn-1""#, with: #""id":"turn-2""#)
        #expect(changed != original)
        #expect(try !verifies(changed))
        let removed = original.replacingOccurrences(of: #""correlation":{"id":"turn-1","seal":"\#(seal)"},"#, with: "")
        #expect(removed != original)
        #expect(try !verifies(removed))
        // Copying the first line's correlation onto the second, which had none.
        let added = lines[0] + "\n" + lines[1].replacingOccurrences(
            of: #""client""#, with: #""correlation":{"id":"turn-1","seal":"\#(seal)"},"client""#) + "\n"
        let addedElsewhere = added == original
            ? lines[0] + "\n" + "{" + #""correlation":{"id":"turn-1","seal":"\#(seal)"},"# + lines[1].dropFirst() + "\n"
            : added
        #expect(addedElsewhere != original)
        #expect(try !verifies(addedElsewhere))
    }
}
