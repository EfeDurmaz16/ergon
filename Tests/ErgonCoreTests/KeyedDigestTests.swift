import CryptoKit
import ErgonCore
import Foundation
import Testing

/// F4: a digest of a short value must not be recoverable by guessing the value.
@MainActor
struct KeyedDigestTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-keyed-\(UUID())")
    private var log: URL { directory.appending(path: "log.jsonl") }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func actions() -> [DynamicTool] {
        [
            DynamicTool.read("answer", description: "a", inputs: [.input("q", String.self)]) { _ in "yes" },
            DynamicTool.approvalRequired(
                "vote", description: "w", inputs: [.input("choice", String.self)],
                preview: { _ in ActionPreview(title: "vote", detail: "") }
            ) { _ in "no" },
        ]
    }

    @Test func aGuessedShortValueDoesNotMatchAnythingInTheLog() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = try ActionRuntime(actions: actions(), receiptsURL: log, content: .digests)
        _ = try await runtime.invoke(named: "answer", argumentsJSON: #"{"q":"7"}"#)
        let approval = try await runtime.stage(named: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        try await runtime.approve(approval.id)
        let text = try String(contentsOf: log, encoding: .utf8)
        // An attacker who reads the log tries the obvious values.
        for guess in ["yes", "no", #"{"q":"7"}"#, #"{"choice":"yes"}"#] {
            #expect(!text.contains(sha256(guess)), "the log holds the plain SHA-256 of \(guess)")
        }
        let unsalted = IdempotencyKey.derive(intent: "", toolName: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        #expect(!text.contains(unsalted), "the idempotency key is a plain hash of the tool and arguments")
    }

    @Test func theKeyFileIsPrivateAndStableAcrossOpens() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var runtime: ActionRuntime? = try ActionRuntime(actions: actions(), receiptsURL: log, content: .digests)
        let first = try await runtime!.stage(named: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        try await runtime!.approve(first.id)
        let key = log.appendingPathExtension("key")
        let attributes = try FileManager.default.attributesOfItem(atPath: key.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.int16Value == 0o600)
        #expect((attributes[.size] as? NSNumber)?.intValue == 32)
        let bytes = try Data(contentsOf: key)
        runtime = nil
        // A second open reads the same key, so the same call is still a duplicate.
        try await Task.sleep(for: .milliseconds(50))
        let reopened = try ActionRuntime(actions: actions(), receiptsURL: log, content: .digests)
        await #expect(throws: ActionRuntime.InvocationError.alreadyCompleted("vote")) {
            try await reopened.stage(named: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        }
        #expect(try Data(contentsOf: key) == bytes)
    }

    @Test func aKeyFileThatIsNotAPrivateRegularFileIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let elsewhere = directory.appending(path: "elsewhere")
        try Data(repeating: 1, count: 32).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: log.appendingPathExtension("key"), withDestinationURL: elsewhere)
        let runtime = try ActionRuntime(actions: actions(), receiptsURL: log, content: .digests)
        await #expect(throws: (any Error).self) {
            try await runtime.stage(named: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        }
        let short = directory.appending(path: "short.jsonl")
        try Data(repeating: 1, count: 5).write(to: short.appendingPathExtension("key"))
        let other = try ActionRuntime(actions: actions(), receiptsURL: short, content: .digests)
        await #expect(throws: (any Error).self) {
            try await other.stage(named: "vote", argumentsJSON: #"{"choice":"yes"}"#)
        }
    }
}
