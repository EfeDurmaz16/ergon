import ErgonMCP
import Foundation
import Testing

@MainActor
struct ReceiptPermissionTests {
    /// A log in a folder others can read, such as one named by ERGON_RECEIPTS_DIR, must still be
    /// private: with `.full` it holds arguments and results in plain text.
    @Test func theLogAndItsHeadAreReadableOnlyByTheUser() async throws {
        let directory = URL.temporaryDirectory.appending(path: "ergon-perm-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appending(path: "receipts.jsonl")
        let read = DynamicTool.read("peek", description: "p", inputs: []) { _ in "secret" }
        let runtime = try ActionRuntime(actions: [read], receiptsURL: log, content: .full)
        _ = try await runtime.invoke(named: "peek", argumentsJSON: "{}")
        for url in [log, log.appendingPathExtension("head")] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600, "\(url.lastPathComponent) is \(String(mode ?? -1, radix: 8))")
        }
    }
}
