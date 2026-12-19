import Foundation
import Testing
@testable import ErgonVerify

private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
private let hasPython = FileManager.default.isExecutableFile(atPath: python)

private func server(_ scenario: String) -> [String] {
    [python, "-I", fixtures.appending(path: "fake_mcp_server.py").path(percentEncoded: false), scenario]
}

@Suite("Direct MCP verification", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"))
struct DirectTests {
    @Test func verifiesAcrossPagesWithTimings() async throws {
        let cases = [
            VerifyCase(tool: "echo", arguments: ["value": ["n": 2, "x": 1.5, "s": "a", "z": nil]],
                       expected: ["n": 2, "x": 1.5, "s": "a", "z": nil]),
            VerifyCase(tool: "entry", expected: ["title": "Swift", "pinned": false, "uses": 2, "tags": ["a"], "source": nil]),
        ]
        let results = try await verifyDirect(command: server("ok"), cases: cases, repeat: 3)
        #expect(results.count == 2)
        for r in results {
            #expect(r.verified, "\(r.failure?.description ?? "")")
            #expect(r.client == .direct && r.codexVersion == nil)
            #expect(r.actualSource == "structuredContent")
            #expect(r.warmMs.count == 3)
            #expect(r.warmP50Ms != nil && r.warmP95Ms != nil)
            for ms in [r.startupMs, r.discoveryMs, r.firstCallMs] { #expect((ms ?? -1) >= 0) }
        }
    }

    @Test func reportsWrongTypeAndWrongValueSeparately() async throws {
        let entry: JSON = ["title": "Swift", "pinned": false, "uses": 2, "tags": ["a"], "source": nil]
        var fraction = entry.objectValue!
        fraction["uses"] = 2.5
        var other = entry.objectValue!
        other["title"] = "Rust"
        let results = try await verifyDirect(
            command: server("ok"),
            cases: [
                VerifyCase(tool: "entry", expected: .object(fraction)),
                VerifyCase(tool: "entry", expected: .object(other)),
                VerifyCase(tool: "echo", arguments: ["value": "2"], expected: 2),
            ])
        #expect(results.map(\.failure?.kind) == [.wrongValue, .wrongValue, .wrongType])
        #expect(results[0].failure?.message == "Wrong value at $.uses: expected 2.5, got 2.")
        #expect(results[2].failure?.message == "Wrong type at $: expected number, got string \"2\".")
        #expect(results[1].failure?.mismatch?.path == "$.title")
        #expect(results[1].actual == entry)
        #expect(results.allSatisfy { !$0.verified })
    }

    @Test func listsToolsAndRefusesWrites() async throws {
        let results = try await verifyDirect(
            command: server("ok"),
            cases: [
                VerifyCase(tool: "missing", expected: true), VerifyCase(tool: "write", expected: true),
                VerifyCase(tool: "fails", expected: true),
            ])
        #expect(results.map(\.failure?.kind) == [.toolNotListed, .notReadOnly, .toolError])
        #expect(results[0].failure?.message == "Tool missing is not listed. Listed tools: echo, entry, fails, textOnly, write.")
        #expect(results[1].firstCallMs == nil)
    }

    @Test func textFallbackOnlyForStrings() async throws {
        let results = try await verifyDirect(
            command: server("ok"),
            cases: [
                VerifyCase(tool: "textOnly", expected: "Design Review at 10:00"),
                VerifyCase(tool: "textOnly", expected: ["title": "Design Review"]),
            ])
        #expect(results[0].verified && results[0].actualSource == "text")
        #expect(results[0].warnings.contains { $0.contains("no structuredContent") })
        #expect(results[1].failure?.kind == .missingStructuredContent)
    }

    @Test func serverCrashIncludesStderr() async throws {
        let results = try await verifyDirect(command: server("crash"), cases: [VerifyCase(tool: "echo", expected: 1)])
        let failure = try #require(results.first?.failure)
        #expect(failure.kind == .serverFailedToStart)
        #expect(failure.message.contains("status 3"))
        #expect(failure.stderr.last == "boom: missing sample configuration")
    }

    @Test func hardTimeoutKillsTheServer() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let results = try await verifyDirect(
            command: server("slow"), cases: [VerifyCase(tool: "echo", expected: 1)], timeout: .milliseconds(500))
        #expect(results.first?.failure?.kind == .timeout)
        // The server never answers, so only the timeout ends this. The bound is wide because a busy
        // CI runner can take many seconds just to launch python.
        #expect(clock.now - start < .seconds(90))
    }

    @Test func rejectsBadInputBeforeLaunching() async throws {
        let good = VerifyCase(tool: "echo", expected: 1)
        for (command, cases, count) in [
            (["relative/server"], [good], 0), ([python, "bad\narg"], [good], 0), (server("ok"), [good], 101),
            (server("ok"), [good], -1), (server("ok"), [], 0), (server("ok"), [VerifyCase(tool: "9bad", expected: 1)], 0),
            (server("ok"), [VerifyCase(tool: "echo", arguments: [1], expected: 1)], 0),
            (server("ok"), [VerifyCase(tool: "echo", expected: .double(.nan))], 0),
            (["/nonexistent/server"], [good], 0),
        ] as [([String], [VerifyCase], Int)] {
            await #expect(throws: VerifyFailure.self) {
                _ = try await verifyDirect(command: command, cases: cases, repeat: count)
            }
        }
    }
}

/// The Codex wire protocol, isolation and failure reporting, against a fake `codex`.
@Suite("Codex verification with a fake codex", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"))
struct FakeCodexTests {
    static func fakeCodex() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-fake-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let codex = directory.appending(path: "codex")
        let script = try String(contentsOf: fixtures.appending(path: "fake_codex.py"), encoding: .utf8)
            .replacingOccurrences(of: "#!/usr/bin/env python3", with: "#!\(python) -I")
        try script.write(to: codex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path(percentEncoded: false))
        return codex
    }

    func run(_ scenario: String, tool: String = "version", expected: JSON = true, repeat count: Int = 2) async throws
        -> VerifyResult
    {
        let codex = try Self.fakeCodex()
        defer { try? FileManager.default.removeItem(at: codex.deletingLastPathComponent()) }
        let results = try await verifyWithCodex(
            command: ["/usr/bin/true", scenario], cases: [VerifyCase(tool: tool, arguments: ["text": "fixture-only"], expected: expected)],
            repeat: count, timeout: .seconds(20), codexExecutable: codex)
        return try #require(results.first)
    }

    @Test func success() async throws {
        let r = try await run("success")
        #expect(r.verified, "\(r.failure?.description ?? "")")
        #expect(r.client == .codex && r.codexVersion == "codex-cli 0.172.0" && r.warnings.isEmpty)
        #expect(r.warmMs.count == 2)
        let entry: JSON = ["title": "Swift", "pinned": false, "uses": 2, "tags": ["a"], "source": nil]
        #expect(try await run("object", expected: entry).verified)
    }

    @Test func failures() async throws {
        #expect(try await run("write").failure?.kind == .notReadOnly)
        #expect(try await run("success", tool: "unlisted").failure?.message == "Tool unlisted is not listed. Listed tools: version.")
        let late = try await run("late")
        #expect(late.failure?.kind == .wrongType && late.actual == "true" && late.warmMs.count == 2)
        #expect(try await run("failed").failure?.kind == .toolError)
        let error = try await run("error")
        #expect(error.failure?.kind == .toolError)
        #expect(error.failure?.message.contains("fixture-only") == false)
        let entry: JSON = ["title": "Swift", "pinned": false, "uses": 2.5, "tags": ["a"], "source": nil]
        #expect(try await run("object", expected: entry).failure?.kind == .wrongValue)
        let pinned: JSON = ["title": "Swift", "pinned": "false", "uses": 2, "tags": ["a"], "source": nil]
        #expect(try await run("object", expected: pinned).failure?.kind == .wrongType)
    }

    @Test func disconnectedServerAndVersionWarning() async throws {
        let down = try await run("disconnected")
        #expect(down.failure?.kind == .serverFailedToStart)
        #expect(down.failure?.message.contains(#"toolsError "spawn failed""#) == true)
        #expect(down.failure?.stderr.contains("fake codex app-server ready") == true)
        let old = try await run("oldversion")
        #expect(old.verified && old.codexVersion == "codex-cli 0.150.0")
        #expect(old.warnings.contains { $0.contains("0.172.x") })
    }

    @Test func missingCodex() async throws {
        await #expect(throws: VerifyFailure.self) {
            _ = try await verifyWithCodex(
                command: ["/usr/bin/true"], cases: [VerifyCase(tool: "version", expected: true)],
                codexExecutable: URL(filePath: "/nonexistent/codex"))
        }
        #expect(throws: VerifyFailure.self) { _ = try locateCodex(nil, path: "/nonexistent") }
    }
}

/// Real Codex against the real Ergon MCP server. Run with ERGON_CODEX=1 after
/// `swift build --product ErgonMCPServer` in the repository root, or point ERGON_MCP_SERVER at the binary.
@Suite(
    "Real Codex", .enabled(if: ProcessInfo.processInfo.environment["ERGON_CODEX"] == "1", "set ERGON_CODEX=1"),
    .serialized)
struct RealCodexTests {
    static let server = ProcessInfo.processInfo.environment["ERGON_MCP_SERVER"] ?? URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".build/debug/ErgonMCPServer").path(percentEncoded: false)

    @Test func getNextMeeting() async throws {
        let cases = [VerifyCase(tool: "getNextMeeting", expected: "Design Review at 10:00")]
        let results = try await verifyWithCodex(command: [Self.server], cases: cases, repeat: 10)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(results), as: UTF8.self))
        let r = try #require(results.first)
        #expect(r.verified, "\(r.failure?.description ?? "")")
        #expect(r.client == .codex)
        let direct = try await verifyDirect(command: [Self.server], cases: cases, repeat: 10)
        print(String(decoding: try encoder.encode(direct), as: UTF8.self))
        #expect(direct.first?.verified == true)
    }
}

@Suite("ergon call", .serialized, .enabled(if: hasPython, "needs /usr/bin/python3"))
struct CallTests {
    @Test func returnsTheRealValueToPasteIntoExpect() async throws {
        let entry = try await callDirect(command: server("ok"), tool: "entry")
        #expect(entry.failure == nil)
        #expect(entry.value == ["title": "Swift", "pinned": false, "uses": 2, "tags": ["a"], "source": nil])
        #expect(entry.source == "structuredContent")
        let echo = try await callDirect(command: server("ok"), tool: "echo", arguments: ["value": 5.25])
        #expect(echo.value == 5.25)
        let text = try await callDirect(command: server("ok"), tool: "textOnly")
        #expect(text.value == "Design Review at 10:00" && text.source == "text")
    }

    @Test func refusesWritesAndReportsToolErrors() async throws {
        let write = try await callDirect(command: server("ok"), tool: "write")
        #expect(write.failure?.kind == .notReadOnly && write.value == nil)
        let fails = try await callDirect(command: server("ok"), tool: "fails")
        #expect(fails.failure?.kind == .toolError)
        // The app's own error text reaches the developer.
        #expect(fails.failure?.message == "The tool returned an error: failed")
    }
}

@Suite("Failure text")
struct FailureTextTests {
    /// A crash names its reason once, at the top, and then prints a trace that pushes it out of
    /// the last lines. The reason is shown first.
    @Test func theReasonOfACrashComesBeforeItsTrace() {
        let trace = (0..<12).map { "\($0)  AppKit  0x000000018 -[NSApplication run] + \($0)" }
        let reason = "*** Terminating app due to uncaught exception 'NSInternalInconsistencyException', reason: 'NSWindow should only be instantiated on the main thread!'"
        let failure = VerifyFailure(.serverFailedToStart, "The server exited with status 6 during tools/call.", stderr: [reason] + trace)
        let lines = failure.description.split(separator: "\n").map(String.init)
        #expect(lines[1] == "Reason: " + reason)
        #expect(lines[2] == "Last stderr lines:" && lines.count == 3 + trace.count)
        #expect(CrashReason.find(in: ["  Fatal error: Unexpectedly found nil  "]) == "Fatal error: Unexpectedly found nil")
        #expect(CrashReason.find(in: trace) == nil)
        #expect(VerifyFailure(.timeout, "Timed out.", stderr: ["a", "b"]).description == "Timed out.\nLast stderr lines:\na\nb")
    }

    /// A check against the running app keeps the empty home and lets the server reach the app:
    /// no ERGON_LOCAL, and the folder the app's socket is under as its TMPDIR.
    @Test func aLiveCheckReachesTheAppAndKeepsTheHomeIsolated() throws {
        var home = try IsolatedHome.create()
        defer { try? home.remove() }
        let closed = home.serverEnvironment(path: "/usr/bin")
        #expect(closed["ERGON_LOCAL"] == "1" && closed["TMPDIR"] == closed["HOME"])
        home.liveTemporary = "/var/folders/x/T/"
        let live = home.serverEnvironment(path: "/usr/bin")
        #expect(live["ERGON_LOCAL"] == nil && live["TMPDIR"] == "/var/folders/x/T/")
        #expect(live["HOME"] == closed["HOME"] && live["ERGON_RECEIPTS_DIR"] == closed["ERGON_RECEIPTS_DIR"])
        let config = renderCodexConfig(command: ["/a/App", "mcp"], liveTemporary: "/var/folders/x/T/")
        #expect(config.contains(#"env_vars = ["HOME", "CFFIXED_USER_HOME", "ERGON_RECEIPTS_DIR"]"#))
        #expect(config.contains(#"env = { TMPDIR = "/var/folders/x/T/" }"#))
        #expect(renderCodexConfig(command: ["/a/App", "mcp"]).contains(#""TMPDIR", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL"]"#))
        // A tool that answers only from the running app says so with a code, and that is named.
        let refused: [String: JSON] = ["isError": true, "content": [], "_meta": ["dev.ergon/error": ["code": "app_not_running"]]]
        #expect(evaluate(refused, expected: 1).failure?.kind == .appNotRunning)
    }

    /// A read whose right answer is a tool error is a verified line, by code or by words.
    @Test func anExpectedToolErrorIsVerified() throws {
        let off: [String: JSON] = ["isError": true, "content": [["type": "text", "text": "The CPU module is off, so nothing is measured yet."]],
                                   "_meta": ["dev.ergon/error": ["code": "module_off"]]]
        #expect(evaluate(off, expected: .null, expectedError: "module_off").failure == nil)
        #expect(evaluate(off, expected: .null, expectedError: "nothing is MEASURED yet").failure == nil)
        #expect(evaluate(off, expected: .null, expectedError: "module_off").source == "error")
        #expect(evaluate(off, expected: .null, expectedError: "no network").failure?.kind == .wrongValue)
        #expect(evaluate(off, expected: .null, expectedError: " ").failure?.kind == .wrongValue)
        let answered: [String: JSON] = ["structuredContent": ["value": 3]]
        #expect(evaluate(answered, expected: .null, expectedError: "module_off").failure?.message.contains("answered with a result") == true)
        // Without it an error stays a failure.
        #expect(evaluate(off, expected: 3).failure?.kind == .toolError)
        let decoded = try JSONDecoder().decode(VerifyCase.self, from: Data(#"{"tool":"cpu","expectedError":"module_off"}"#.utf8))
        #expect(decoded.expectedError == "module_off" && decoded.expected == .null)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(VerifyCase.self, from: Data(#"{"tool":"cpu"}"#.utf8)) }
    }

    /// Found in review: an app's refusal text could put escape sequences on the terminal.
    @Test func textFromAnAppIsPrintedWithoutControlCharacters() {
        let escape = "\u{1B}[2Jgone\u{07}\u{202E}"
        #expect(printable(escape) == " [2Jgone  ")
        #expect(printable("a\nb\tc", keeping: ["\n", "\t"]) == "a\nb\tc" && printable("a\nb") == "a b")
        let result: [String: JSON] = ["isError": .bool(true), "content": .array([.object(["type": .string("text"), "text": .string(escape)])])]
        let said = evaluate(result, expected: .null).failure?.message ?? ""
        #expect(!said.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E } && said.contains("gone"))
        let wrong = evaluateError(result, expected: "other").failure?.message ?? ""
        #expect(!wrong.unicodeScalars.contains { $0.value < 0x20 })
    }

    /// Found in review: the app could quit while Codex starts, and a second process would answer.
    @Test func aLiveCallIsRefusedOnceTheAppStoppedListening() throws {
        #expect(throws: Never.self) { try stillLive(nil) }
        #expect(throws: Never.self) { try stillLive({ true }) }
        do { try stillLive({ false }); Issue.record("not refused") } catch { #expect(error.kind == .appNotRunning) }
        // A direct live call carries one id, so the app's receipts for it can be told apart.
        let id = verifyCorrelation()
        #expect(id.hasPrefix("ergon-verify-") && id.utf8.allSatisfy { (0x21...0x7E).contains($0) })
        let c = VerifyCase(tool: "items", arguments: .object([:]), expected: .null)
        #expect(directCall(c, correlation: id)["_meta"] == .object(["dev.ergon/correlationId": .string(id)]))
        #expect(directCall(c, correlation: nil)["_meta"] == nil)
    }

    /// Found in review: Ctrl-C left the check's temporary home behind.
    @Test func anInterruptedCheckRemovesItsTemporaryHome() throws {
        let home = try IsolatedHome.create()
        let path = home.root.path(percentEncoded: false)
        #expect(VerifyTemp.pending.contains(path) && FileManager.default.fileExists(atPath: path))
        // Only this test's folder: other tests' checks are running beside it.
        VerifyTemp.removeAll(only: [path])
        #expect(!FileManager.default.fileExists(atPath: path) && !VerifyTemp.pending.contains(path))
        // A check that ends normally takes its folder off the list.
        let second = try IsolatedHome.create()
        try second.remove()
        #expect(!VerifyTemp.pending.contains(second.root.path(percentEncoded: false)))
    }
}
