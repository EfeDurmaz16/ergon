@testable import ErgonCore
import Foundation
import Testing

/// `ergon log` (Tools/Sources/ErgonLog) cannot import ErgonCore, so it decodes receipts with its
/// own mirror of `Receipt` and recomputes the hashes itself. Its tests read a fixture this file
/// writes through the real store. These tests fail when the store's format moves away from it.
@MainActor @Suite(.serialized)
struct LogFixtureTests {
    static let fixtures = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Tools/Tests/ErgonLogTests/Fixtures")
    static let fixture = fixtures.appending(path: "receipts.jsonl")
    static let advice = "The receipt format changed. Update the mirror in Tools/Sources/ErgonLog, then "
        + "regenerate the fixture with ERGON_WRITE_LOG_FIXTURE=1 swift test --filter LogFixtureTests."

    // ErgonLogTests assert that neither appears in `ergon log` output.
    nonisolated static let secretArgument = "SECRET-ARG-5b1d"
    nonisolated static let secretResult = "SECRET-RESULT-8e2c"
    nonisolated static let writing = ProcessInfo.processInfo.environment["ERGON_WRITE_LOG_FIXTURE"] == "1"

    // Skipped while the fixture is being rewritten; the writer checks its own output.
    @Test(.disabled(if: writing)) func theLogFixtureMatchesWhatTheStoreWrites() async throws {
        #expect(ReceiptStore.verifyChain(at: Self.fixture), "\(Self.advice)")
        // verifyChain still passes when a new optional field appears, because old lines decode
        // without it. Comparing the shape of a fresh log catches that too.
        let directory = URL.temporaryDirectory.appending(path: "ergon-log-fixture-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fresh = try await Self.writeLog(in: directory)
        let expected = try Self.shape(of: fresh)
        let actual = try Self.shape(of: Self.fixture)
        #expect(actual == expected, "\(Self.advice)\nstore writes: \(expected)\nfixture has: \(actual)")
    }

    @Test(.enabled(if: writing))
    func writeTheLogFixture() async throws {
        let directory = URL.temporaryDirectory.appending(path: "ergon-log-fixture-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = try await Self.writeLog(in: directory)
        let fm = FileManager.default
        try fm.createDirectory(at: Self.fixtures, withIntermediateDirectories: true)
        for name in ["receipts.jsonl", "receipts.jsonl.head"] {
            let target = Self.fixtures.appending(path: name)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: directory.appending(path: name), to: target)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        }
        #expect(ReceiptStore.verifyChain(at: Self.fixture))
        #expect(log.lastPathComponent == "receipts.jsonl")
    }

    /// Six receipts: a read that ran (with a correlation id), a read that failed, an approved write (its pending marker,
    /// then its result), a denied write, and a pending marker that never resolved, as when the
    /// process dies mid-call. Arguments and results are kept in full and carry the secrets.
    static func writeLog(in directory: URL) async throws -> URL {
        struct LookupFailed: Error, CustomStringConvertible {
            var description: String { "no note matches \(LogFixtureTests.secretResult)" }
        }
        let log = directory.appending(path: "receipts.jsonl")
        let arguments = #"{"text":"note \#(secretArgument)"}"#
        do {
            let actions: [DynamicTool] = [
                .read("lookupNote", description: "Find a note", argument: "query") { (query: String) in
                    if query.hasPrefix("missing") { throw LookupFailed() }
                    return "found \(LogFixtureTests.secretResult)"
                },
                .approvalRequired(
                    "saveNote", description: "Save a note", argument: "text",
                    preview: { ActionPreview(title: "Save", detail: $0) },
                    run: { (_: String) in "saved \(LogFixtureTests.secretResult)" }),
            ]
            let runtime = try ActionRuntime(actions: actions, receiptsURL: log, content: .full)
            // The first read belongs to a client turn, so the fixture also holds the optional `correlation`.
            _ = try await ReceiptCorrelation.$id.withValue("turn-7") {
                try await runtime.invoke(named: "lookupNote", argumentsJSON: #"{"query":"\#(secretArgument)"}"#)
            }
            _ = try? await runtime.invoke(named: "lookupNote", argumentsJSON: #"{"query":"missing \#(secretArgument)"}"#)
            // One call comes from a named client, so the fixture also holds the optional `client` field.
            try await ReceiptClient.$name.withValue("Codex") {
                let approved = try await runtime.stage(named: "saveNote", argumentsJSON: arguments)
                try await runtime.approve(approved.id)
            }
            let denied = try await runtime.stage(named: "saveNote", argumentsJSON: #"{"text":"other \#(secretArgument)"}"#)
            try await runtime.deny(denied.id)
        }
        // The runtime is gone, so its store released the file. Reserve a key and never finish it.
        let store = try ReceiptStore(url: log)
        let interrupted = #"{"text":"third \#(secretArgument)"}"#
        _ = try await store.reserve(
            intent: "", toolName: "saveNote", argumentsJSON: interrupted,
            idempotencyKey: IdempotencyKey.derive(intent: "", toolName: "saveNote", argumentsJSON: interrupted))
        let receipts = await store.all()
        #expect(receipts.map(\.decision) == [.autoRead, .autoRead, .approved, .approved, .denied, .approved])
        return log
    }

    /// Per line: the keys, the decision, and the outcome's case with its keys. Values that vary
    /// between runs (ids, times, hashes) are left out.
    static func shape(of url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n").map { line in
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let outcome = try #require(object["outcome"] as? [String: Any])
            let cases = outcome.map { name, value in
                "\(name){\(((value as? [String: Any])?.keys.sorted() ?? []).joined(separator: ","))}"
            }
            return "\(object.keys.sorted().joined(separator: ",")) \(object["decision"] ?? "?") \(cases.sorted())"
        }
    }
}
