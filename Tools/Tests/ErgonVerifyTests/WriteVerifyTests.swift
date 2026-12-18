import Foundation
import Testing

@testable import ErgonVerify

private let python = "/usr/bin/python3"
private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")

private func server(_ scenario: String) -> [String] {
    [python, "-I", fixtures.appending(path: "fake_write_server.py").path(percentEncoded: false), scenario]
}

private let writes = [
    WriteExpectation(tool: "save", expected: "saved"),
    WriteExpectation(tool: "wipe", strong: true, repeats: .exactlyOnce, expected: "saved"),
    WriteExpectation(tool: "ping", repeats: .repeatable, expected: "saved"),
]

@Suite("Write verification", .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: python), "needs /usr/bin/python3"))
struct WriteVerifyTests {
    @Test func aClosedAppThatRefusesEveryWriteVerifies() async throws {
        let results = try await verifyWritesClosed(command: server("closed"), writes: writes, reads: ["peek"])
        #expect(results.map(\.tool) == ["save", "wipe", "ping"])
        #expect(results.filter(\.verified).count == results.count)
        #expect(results[0].checks.count == 2)
    }

    @Test func aWriteThatRunsWithoutApprovalFails() async throws {
        let results = try await verifyWritesClosed(command: server("runs"), writes: writes)
        let failure = try #require(results[0].failure)
        #expect(failure.kind == .writeContract)
        #expect(failure.message.contains("nobody approved"))
        #expect(results[1].verified && results[2].verified)
    }

    @Test func aWriteListedAsReadOnlyFails() async throws {
        let results = try await verifyWritesClosed(command: server("asread"), writes: writes)
        #expect(results[0].failure?.kind == .writeContract)
        #expect(results[0].failure?.message.contains("read-only") == true)
    }

    @Test func aWriteWithoutStatedRulesFails() async throws {
        let results = try await verifyWritesClosed(command: server("norules"), writes: writes)
        #expect(results[0].failure?.message.contains("states no rules") == true)
    }

    @Test func aStrongWriteServedWithAPlainPromptFails() async throws {
        let results = try await verifyWritesClosed(command: server("wrongrules"), writes: writes)
        #expect(results[0].verified)
        #expect(results[1].failure?.message.contains("marked strong") == true)
    }

    @Test func repeatRulesMustMatchTheManifest() async throws {
        var wrong = writes
        wrong[0].repeats = .repeatable
        let results = try await verifyWritesClosed(command: server("closed"), writes: wrong)
        #expect(results[0].failure?.message.contains("repeatable") == true)
    }

    @Test func aWriteTheManifestDoesNotKnowIsReported() async throws {
        let results = try await verifyWritesClosed(command: server("extra"), writes: writes, reads: ["peek"])
        #expect(results.count == 4)
        #expect(results[3].tool == "purge")
        #expect(results[3].failure?.kind == .writeContract)
    }

    @Test func aManifestReadServedAsAWriteIsReported() async throws {
        let results = try await verifyWritesClosed(command: server("closed"), writes: Array(writes.dropLast()), reads: ["ping"])
        #expect(results.last?.tool == "ping")
        #expect(results.last?.failure?.message.contains("as a read") == true)
    }

    @Test func aRefusalWithoutACodeFails() async throws {
        let results = try await verifyWritesClosed(command: server("nocode"), writes: writes)
        #expect(results[0].failure?.message.contains("no error code") == true)
    }

    @Test func aMissingWriteIsNotListed() async throws {
        let results = try await verifyWritesClosed(command: server("closed"), writes: [WriteExpectation(tool: "gone")])
        #expect(results[0].failure?.kind == .toolNotListed)
    }

    @Test func theLiveWalkChecksDenyApproveAndTheDuplicate() async throws {
        let prompts = Prompts()
        let results = try await verifyWritesLive(command: server("live"), writes: writes, app: "Fixture") { line in
            prompts.add(line)
        }
        #expect(results.filter(\.verified).count == 3)
        #expect(results[0].checks.count == 3)
        #expect(results[2].checks.count == 2)  // repeatable: no duplicate step
        let asked = prompts.all
        #expect(asked.count == 6)
        #expect(asked[3].contains("Touch ID"))
    }

    @Test func theLiveWalkFailsWhenARepeatRunsAgain() async throws {
        let results = try await verifyWritesLive(command: server("livenodup"), writes: [writes[0]], app: "Fixture") { _ in }
        #expect(results[0].failure?.message.contains("expected the code duplicate") == true)
    }

    @Test func theLiveWalkSkipsAWriteWithNoExample() async throws {
        let results = try await verifyWritesLive(
            command: server("live"), writes: [WriteExpectation(tool: "save")], app: "Fixture") { _ in }
        #expect(!results[0].verified && results[0].failure == nil && results[0].warnings.count == 1)
    }
}

private final class Prompts: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
