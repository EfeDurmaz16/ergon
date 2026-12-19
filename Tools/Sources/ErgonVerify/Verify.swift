import CryptoKit
import Foundation

/// Which path produced a result. A result labeled `.codex` always came from a real
/// `codex app-server` session; `.direct` means the verifier spoke MCP to the server itself.
public enum VerifyClient: String, Codable, Sendable {
    case codex
    case direct
}

/// One known input and its typed expected result.
public struct VerifyCase: Codable, Sendable, Equatable {
    public var tool: String
    /// Tool arguments. Must be a JSON object.
    public var arguments: JSON
    /// Compared against `structuredContent.value` with exact JSON types.
    public var expected: JSON
    /// Set when the right answer is a tool error (a module that is off, nothing measured yet):
    /// the error's `dev.ergon/error` code, or words its sentence contains. `expected` is then unused.
    public var expectedError: String?

    public init(tool: String, arguments: JSON = .object([:]), expected: JSON, expectedError: String? = nil) {
        self.tool = tool
        self.arguments = arguments
        self.expected = expected
        self.expectedError = expectedError
    }

    private enum CodingKeys: String, CodingKey { case tool, arguments, input, expected, expectedError }

    /// Also accepts Connect's `case.json`, which names the arguments `input`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = try c.decode(String.self, forKey: .tool)
        arguments =
            try c.decodeIfPresent(JSON.self, forKey: .arguments)
            ?? c.decodeIfPresent(JSON.self, forKey: .input) ?? .object([:])
        expectedError = try c.decodeIfPresent(String.self, forKey: .expectedError)
        expected = try c.decodeIfPresent(JSON.self, forKey: .expected) ?? .null
        if expectedError == nil, !c.contains(.expected) {
            throw DecodingError.keyNotFound(CodingKeys.expected, .init(codingPath: c.codingPath, debugDescription: "A case needs expected or expectedError."))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tool, forKey: .tool)
        try c.encode(arguments, forKey: .arguments)
        try c.encode(expected, forKey: .expected)
        try c.encodeIfPresent(expectedError, forKey: .expectedError)
    }
}

/// Why a verification failed. Thrown for bad input and a missing Codex; otherwise carried
/// in `VerifyResult.failure`.
public struct VerifyFailure: Error, Codable, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: String, Codable, Sendable {
        case invalidInput
        case codexMissing
        /// Codex could not be launched, or its app-server protocol did not answer as expected.
        case codexFailed
        case serverFailedToStart
        case toolNotListed
        case notReadOnly
        case toolError
        case missingStructuredContent
        case wrongType
        case wrongValue
        case timeout
        case protocolError
        /// A write is listed, annotated or refused in a way that breaks the write contract.
        case writeContract
        /// The tool answers only from the running app, and the app is closed.
        case appNotRunning
    }

    public var kind: Kind
    public var message: String
    /// The last lines of the launched process's standard error (Codex, or the server in direct mode).
    public var stderr: [String]
    /// For wrongType and wrongValue: where the values first differ.
    public var mismatch: JSONMismatch?

    public init(_ kind: Kind, _ message: String, stderr: [String] = [], mismatch: JSONMismatch? = nil) {
        self.kind = kind
        self.message = message
        self.stderr = stderr
        self.mismatch = mismatch
    }

    public var description: String {
        guard !stderr.isEmpty else { return message }
        // Why it stopped comes before where: the trace below it is for looking things up.
        let reason = CrashReason.find(in: stderr)
        let rest = stderr.filter { $0 != reason }
        return message + (reason.map { "\nReason: \($0)" } ?? "") + (rest.isEmpty ? "" : "\nLast stderr lines:\n" + rest.joined(separator: "\n"))
    }
}

public struct VerifyResult: Codable, Sendable {
    public var verified: Bool
    public var client: VerifyClient
    /// `codex --version` output, for the codex path.
    public var codexVersion: String?
    public var serverCommand: [String]
    public var tool: String
    public var arguments: JSON
    public var expected: JSON
    /// The value compared against `expected`, from the last call made for this case.
    public var actual: JSON?
    /// `structuredContent` (`structuredContent.value`) or `text` (the single text content
    /// item of a server that returns no structured content, compared only to a string expectation).
    public var actualSource: String?
    /// Isolated configuration, process start, initialization (and thread creation for Codex).
    public var startupMs: Double?
    /// Tool listing and descriptor checks after startup.
    public var discoveryMs: Double?
    public var firstCallMs: Double?
    public var warmMs: [Double]
    /// Nearest-rank percentiles of the warm calls; nil without repeats.
    public var warmP50Ms: Double?
    public var warmP95Ms: Double?
    public var failure: VerifyFailure?
    public var warnings: [String]
}

/// The Codex release whose experimental app-server protocol this verifier was written against.
public let testedCodexVersionPrefix = "0.172."

// MARK: - Entry points

/// Verifies each case through a real `codex app-server` session: a throwaway CODEX_HOME,
/// a model provider that cannot answer, dead proxies, no shell, plugins, apps or hooks; then
/// `initialize`, `thread/start` (ephemeral, read-only), `mcpServerStatus/list` and
/// `mcpServer/tool/call`. No model turn runs and `~/.codex` is never read.
///
/// Only run trusted local servers: annotations are declarations, not sandboxing.
///
/// Starting Codex has its own budget, `startupTimeout`: it covers `initialize` and
/// `thread/start`, during which Codex starts the server under test, and on a busy Mac that alone
/// took 30 to 40 seconds. `progress` gets a line every ten seconds of that wait.
public func verifyWithCodex(
    command: [String], cases: [VerifyCase], repeat repeatCount: Int = 0, timeout: Duration = .seconds(65),
    startupTimeout: Duration = .seconds(180), codexExecutable: URL? = nil, serverEnvironment: [String: String] = [:],
    live: Bool = false, liveCheck: (@Sendable () -> Bool)? = nil, progress: (@Sendable (String) -> Void)? = nil
) async throws -> [VerifyResult] {
    try validate(command: command, cases: cases, repeatCount: repeatCount)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let codex = try locateCodex(codexExecutable, path: path)
    let home: IsolatedHome
    do {
        var created = try IsolatedHome.create(command: command)
        created.extra = serverEnvironment
        if live { created.liveTemporary = liveSocketBase() }
        home = created
        try home.writeCodexConfig(command: command)
    } catch {
        throw VerifyFailure(.codexFailed, "Cannot prepare an isolated Codex home. Check temporary directory permissions.")
    }
    var results = await CodexRun(
        codex: codex, home: home, path: path, command: command, cases: cases, repeatCount: repeatCount,
        timeout: timeout, startupTimeout: startupTimeout, liveCheck: liveCheck, progress: progress
    ).run()
    cleanUp(home, &results)
    return results
}

/// Verifies each case by speaking MCP over stdio to the server directly: `initialize`,
/// `notifications/initialized`, `tools/list`, `tools/call`. Fast, and usable for clients we
/// cannot drive. Results are labeled `.direct`; this never claims a Codex verification.
public func verifyDirect(
    command: [String], cases: [VerifyCase], repeat repeatCount: Int = 0, timeout: Duration = .seconds(30),
    serverEnvironment: [String: String] = [:], live: Bool = false, liveCheck: (@Sendable () -> Bool)? = nil
) async throws -> [VerifyResult] {
    try validate(command: command, cases: cases, repeatCount: repeatCount)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let home: IsolatedHome
    do {
        var created = try IsolatedHome.create(command: command)
        created.extra = serverEnvironment
        if live { created.liveTemporary = liveSocketBase() }
        home = created
    } catch {
        throw VerifyFailure(.invalidInput, "Cannot create a temporary directory for the server.")
    }
    var results = await DirectRun(
        home: home, path: path, command: command, cases: cases, repeatCount: repeatCount, timeout: timeout,
        liveCheck: liveCheck, correlation: live ? verifyCorrelation() : nil
    ).run()
    cleanUp(home, &results)
    return results
}

private func cleanUp(_ home: IsolatedHome, _ results: inout [VerifyResult]) {
    do {
        try home.remove()
    } catch {
        let note = "Could not remove the temporary directory \(home.root.path(percentEncoded: false))."
        for i in results.indices { results[i].warnings.append(note) }
    }
}

// MARK: - Validation

func validate(command: [String], cases: [VerifyCase], repeatCount: Int) throws(VerifyFailure) {
    func hasControl(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }
    guard let executable = command.first, executable.hasPrefix("/") else {
        throw VerifyFailure(.invalidInput, "The server command needs an absolute executable path.")
    }
    guard !command.contains(where: hasControl) else {
        throw VerifyFailure(.invalidInput, "Server path and arguments cannot contain control characters.")
    }
    guard FileManager.default.isExecutableFile(atPath: executable) else {
        throw VerifyFailure(.invalidInput, "No executable at \(executable). Build the server first.")
    }
    guard (0...100).contains(repeatCount) else {
        throw VerifyFailure(.invalidInput, "Repeat must be between 0 and 100.")
    }
    guard !cases.isEmpty else { throw VerifyFailure(.invalidInput, "Give at least one case.") }
    for c in cases {
        guard isValidToolName(c.tool) else {
            throw VerifyFailure(.invalidInput, "Tool name \"\(c.tool)\" must match [A-Za-z][A-Za-z0-9_-]{0,127}.")
        }
        guard case .object = c.arguments, c.arguments.isValidDocument() else {
            throw VerifyFailure(.invalidInput, "Arguments for \(c.tool) must be a JSON object.")
        }
        guard c.expected.isValidDocument() else {
            throw VerifyFailure(
                .invalidInput, "Expected value for \(c.tool) must be finite JSON at most 32 levels deep.")
        }
    }
}

/// `ergon_apps` is the catalog's own tool. When it is all there is, or the app's tools are
/// missing, the fix is in the catalog and not in the app.
func catalogHint(_ listed: [String], wanted: String) -> String {
    guard listed.contains("ergon_apps") else { return "" }
    if listed == ["ergon_apps"] {
        return " This server is the Ergon catalog, and it serves no app here: verify runs it with an empty home."
            + " Run `ergon verify --catalog`, which passes your catalog folder through, and check `ergon catalog list`."
    }
    let app = wanted.components(separatedBy: "__").first ?? wanted
    return " The catalog does not serve it. `ergon catalog list` shows what is registered; `ergon catalog allow \(app)` allows its reads."
}

func isValidToolName(_ name: String) -> Bool {
    let scalars = Array(name.unicodeScalars)
    guard let first = scalars.first, scalars.count <= 128, first.isASCII, first.properties.isAlphabetic else {
        return false
    }
    return scalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_" || $0 == "-") }
}

func locateCodex(_ explicit: URL?, path: String) throws(VerifyFailure) -> URL {
    if let explicit {
        guard FileManager.default.isExecutableFile(atPath: explicit.path(percentEncoded: false)) else {
            throw VerifyFailure(.codexMissing, "No Codex executable at \(explicit.path(percentEncoded: false)).")
        }
        return explicit
    }
    for directory in path.split(separator: ":") where !directory.isEmpty {
        let candidate = URL(filePath: String(directory)).appending(path: "codex")
        if FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) { return candidate }
    }
    throw VerifyFailure(
        .codexMissing,
        "Codex CLI was not found on PATH. Install Codex CLI \(testedCodexVersionPrefix)x, or use direct verification, which does not need Codex."
    )
}

/// Nearest-rank percentile of an unsorted sample.
func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
    return sorted[min(max(rank, 1), sorted.count) - 1]
}

// MARK: - JSON-RPC over a line process

enum RPCError: Error {
    case line(LineError)
    case remote(code: Int64?, message: String)
    case serverRequest(String)
    case badReply(String)
}

final class RPC: @unchecked Sendable {
    let process: LineProcess
    let timeout: Duration
    /// MCP frames carry `"jsonrpc": "2.0"`; the Codex app-server protocol omits it.
    let jsonrpc: Bool
    /// Codex: any server-to-client request fails the run. Direct: answer ping, refuse the rest.
    let answerServerRequests: Bool
    private var lastID: Int64 = 0

    init(process: LineProcess, timeout: Duration, jsonrpc: Bool, answerServerRequests: Bool) {
        self.process = process
        self.timeout = timeout * WaitScale.current
        self.jsonrpc = jsonrpc
        self.answerServerRequests = answerServerRequests
    }

    private func frame(_ fields: [String: JSON]) -> JSON {
        var fields = fields
        if jsonrpc { fields["jsonrpc"] = "2.0" }
        return .object(fields)
    }

    func notify(_ method: String, _ params: JSON = .object([:])) throws(RPCError) {
        do { try process.send(frame(["method": .string(method), "params": params])) } catch { throw .line(error) }
    }

    /// `timeout` replaces this client's own wait for the one request, scaled the same way.
    func request(_ method: String, _ params: JSON, timeout override: Duration? = nil) async throws(RPCError) -> [String: JSON] {
        let timeout = override.map { $0 * WaitScale.current } ?? self.timeout
        lastID += 1
        let id = lastID
        do {
            try process.send(frame(["method": .string(method), "params": params, "id": .integer(id)]))
        } catch {
            throw .line(error)
        }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            let remaining = deadline - clock.now
            let message: JSON
            do {
                guard remaining > .zero else { throw LineError.timeout }
                message = try await process.next(timeout: remaining)
            } catch let error as LineError {
                if error == .timeout { process.kill() }
                throw .line(error)
            } catch {
                throw .line(.ended)
            }
            let fields = message.objectValue ?? [:]
            if let incoming = fields["method"]?.stringValue {
                guard let requestID = fields["id"] else { continue }  // a notification
                guard answerServerRequests else { throw .serverRequest(incoming) }
                let reply: JSON =
                    incoming == "ping"
                    ? frame(["id": requestID, "result": .object([:])])
                    : frame([
                        "id": requestID,
                        "error": .object(["code": -32601, "message": "Not supported by the verifier"]),
                    ])
                do { try process.send(reply) } catch { throw .line(error) }
                continue
            }
            guard fields["id"] == .integer(id) else {
                throw .badReply("a reply with id \(fields["id"]?.compactText ?? "none"), expected \(id)")
            }
            if let error = fields["error"] {
                var code: Int64?
                if case .integer(let c) = error["code"] { code = c }
                throw .remote(code: code, message: error["message"]?.stringValue ?? "")
            }
            guard case .object(let result) = fields["result"] else {
                throw .badReply("a reply to \(method) without a result object")
            }
            return result
        }
    }
}

// MARK: - Shared case evaluation

struct Outcome {
    var actual: JSON?
    var source: String?
    var failure: VerifyFailure?
    var warning: String?
}

/// The sentences of a tool result's text content, joined.
func saidText(_ result: [String: JSON]) -> String {
    (result["content"]?.arrayValue ?? []).compactMap { item -> String? in
        guard case .string(let text)? = item.objectValue?["text"] else { return nil }
        return text
    }.joined(separator: " ")
}

/// A case whose right answer is a tool error: the result must be an error whose code is
/// `expected`, or whose sentence contains it (case and surrounding space ignored).
func evaluateError(_ result: [String: JSON], expected: String) -> Outcome {
    let said = saidText(result)
    let isError = result["isError"].map { $0 != .null && $0 != .bool(false) } ?? false
    guard isError else {
        return Outcome(failure: VerifyFailure(.wrongValue, "Expected the tool error \"\(expected)\", and the tool answered with a result instead."))
    }
    let code = errorCode(result)
    let actual = JSON.string(code.map { "\($0): \(said)" } ?? said)
    let wanted = expected.trimmingCharacters(in: .whitespacesAndNewlines)
    if !wanted.isEmpty, code == wanted || said.range(of: wanted, options: .caseInsensitive) != nil {
        return Outcome(actual: actual, source: "error")
    }
    return Outcome(actual: actual, source: "error", failure: VerifyFailure(
        .wrongValue, "Expected the tool error \"\(expected)\". The tool's error was: \(code.map { "[\(printable($0))] " } ?? "")\(printable(String(said.prefix(300))))"))
}

/// Reads a `tools/call`-shaped result and compares it with the expectation.
func evaluate(_ result: [String: JSON], expected: JSON, expectedError: String? = nil) -> Outcome {
    if let expectedError { return evaluateError(result, expected: expectedError) }
    if let flag = result["isError"], flag != .null, flag != .bool(false) {
        if errorCode(result) == "app_not_running" {
            return Outcome(failure: VerifyFailure(.appNotRunning, "The app is not running, and this tool answers only from the running app."))
        }
        // The app wrote this text for the developer running the check, so show it, cut short.
        let said = (result["content"]?.arrayValue ?? []).compactMap { item -> String? in
            guard case .string(let text)? = item.objectValue?["text"] else { return nil }
            return text
        }.joined(separator: " ")
        let detail = said.isEmpty ? "Check the input schema and provider availability." : printable(String(said.prefix(300)))
        return Outcome(failure: VerifyFailure(.toolError, "The tool returned an error: \(detail)"))
    }
    var actual: JSON
    var source = "structuredContent"
    var warning: String?
    switch result["structuredContent"] {
    case .object(let structured)?:
        guard let value = structured["value"] else {
            return Outcome(
                failure: VerifyFailure(
                    .missingStructuredContent,
                    "structuredContent has no \"value\" field (keys: \(structured.keys.sorted().joined(separator: ", ")))."
                ))
        }
        actual = value
    case nil, .null?:
        // A server without an output schema returns only text. Compare that text, but only
        // when a string is expected, and say so.
        let texts = (result["content"]?.arrayValue ?? []).compactMap { item -> String? in
            item["type"] == "text" ? item["text"]?.stringValue : nil
        }
        guard case .string = expected, texts.count == 1, result["content"]?.arrayValue?.count == 1 else {
            return Outcome(
                failure: VerifyFailure(
                    .missingStructuredContent,
                    "The tool returned no structuredContent. Declare an output schema so results carry structuredContent.value."
                ))
        }
        actual = .string(texts[0])
        source = "text"
        warning = "The server returned no structuredContent; compared its single text content item instead."
    default:
        return Outcome(
            failure: VerifyFailure(.missingStructuredContent, "structuredContent is not an object."))
    }
    if let mismatch = compareJSON(expected: expected, actual: actual) {
        let kind: VerifyFailure.Kind = mismatch.isTypeMismatch ? .wrongType : .wrongValue
        return Outcome(
            actual: actual, source: source,
            failure: VerifyFailure(kind, mismatch.description, mismatch: mismatch), warning: warning)
    }
    return Outcome(actual: actual, source: source, warning: warning)
}

/// Checks that a listed tool declares itself read-only and not destructive.
func readOnlyFailure(_ descriptor: JSON, tool: String) -> VerifyFailure? {
    let annotations = descriptor["annotations"]
    guard annotations?["readOnlyHint"] == .bool(true), annotations?["destructiveHint"] != .bool(true) else {
        let shown = annotations?.compactText ?? "none"
        return VerifyFailure(
            .notReadOnly,
            "Verification requires a read-only tool: \(tool) must set readOnlyHint to true and must not set destructiveHint. Annotations: \(shown)."
        )
    }
    return nil
}

/// Runs the calls for each case once the session is up, filling timings and failures.
struct CaseRunner {
    var client: VerifyClient
    var codexVersion: String?
    var command: [String]
    var repeatCount: Int
    var startupMs: Double?
    var discoveryMs: Double?
    var warnings: [String]

    func blank(_ c: VerifyCase) -> VerifyResult {
        VerifyResult(
            verified: false, client: client, codexVersion: codexVersion, serverCommand: command, tool: c.tool,
            arguments: c.arguments, expected: c.expected, actual: nil, actualSource: nil, startupMs: startupMs,
            discoveryMs: discoveryMs, firstCallMs: nil, warmMs: [], warmP50Ms: nil, warmP95Ms: nil, failure: nil,
            warnings: warnings)
    }

    func failed(_ cases: [VerifyCase], _ failure: VerifyFailure) -> [VerifyResult] {
        cases.map {
            var r = blank($0)
            r.failure = failure
            return r
        }
    }

    func run(
        _ c: VerifyCase, tools: [String: JSON], call: (VerifyCase) async throws(VerifyFailure) -> [String: JSON]
    ) async -> VerifyResult {
        var r = blank(c)
        guard let descriptor = tools[c.tool] else {
            let listed = tools.keys.sorted()
            r.failure = VerifyFailure(
                .toolNotListed,
                "Tool \(c.tool) is not listed. Listed tools: \(listed.isEmpty ? "none" : listed.joined(separator: ", "))."
                    + catalogHint(listed, wanted: c.tool))
            return r
        }
        if let failure = readOnlyFailure(descriptor, tool: c.tool) {
            r.failure = failure
            return r
        }
        let clock = ContinuousClock()
        var times: [Double] = []
        for _ in 0...repeatCount {
            let before = clock.now
            let result: [String: JSON]
            do {
                result = try await call(c)
            } catch {
                r.failure = error
                break
            }
            times.append((clock.now - before).milliseconds)
            let outcome = evaluate(result, expected: c.expected, expectedError: c.expectedError)
            r.actual = outcome.actual
            r.actualSource = outcome.source
            if let warning = outcome.warning, !r.warnings.contains(warning) { r.warnings.append(warning) }
            if let failure = outcome.failure {
                r.failure = failure
                break
            }
        }
        r.firstCallMs = times.first
        r.warmMs = Array(times.dropFirst())
        r.warmP50Ms = percentile(r.warmMs, 50)
        r.warmP95Ms = percentile(r.warmMs, 95)
        r.verified = r.failure == nil && times.count == repeatCount + 1
        return r
    }
}

// MARK: - Codex path

struct CodexRun {
    var codex: URL
    var home: IsolatedHome
    var path: String
    var command: [String]
    var cases: [VerifyCase]
    var repeatCount: Int
    var timeout: Duration
    var startupTimeout: Duration = .seconds(180)
    var liveCheck: (@Sendable () -> Bool)?
    var progress: (@Sendable (String) -> Void)?

    func run() async -> [VerifyResult] {
        var runner = CaseRunner(
            client: .codex, codexVersion: nil, command: command, repeatCount: repeatCount, warnings: [])
        let env = home.codexEnvironment(path: path)
        do {
            let version = try await runToCompletion(
                executable: codex, arguments: ["--version"], environment: env, directory: home.root,
                timeout: .seconds(20))
            let text = version.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            runner.codexVersion = text.isEmpty ? nil : text
            let number = text.split(separator: " ").last.map(String.init) ?? text
            if version.status != 0 || !number.hasPrefix(testedCodexVersionPrefix) {
                runner.warnings.append(
                    "Codex reported \"\(text.isEmpty ? "no version" : text)\"; this verifier was tested with \(testedCodexVersionPrefix)x and the experimental app-server methods may differ."
                )
            }
        } catch {
            runner.warnings.append("Could not read the Codex version.")
        }

        let clock = ContinuousClock()
        let start = clock.now
        let process = LineProcess(
            executable: codex, arguments: ["app-server", "--stdio"], environment: env, directory: home.root)
        do {
            try process.start()
        } catch {
            return runner.failed(cases, VerifyFailure(.codexFailed, "Codex could not be launched: \(error)."))
        }
        let rpc = RPC(process: process, timeout: timeout, jsonrpc: false, answerServerRequests: false)

        func failure(
            _ error: RPCError, during method: String, kind: VerifyFailure.Kind = .codexFailed, budget: Duration? = nil
        ) async -> VerifyFailure {
            if case .line(.timeout) = error {
                await process.shutdown(grace: .zero)
                let waited = Int(((budget ?? timeout) * WaitScale.current).seconds)
                return VerifyFailure(
                    .timeout, "Timed out after \(waited) seconds during \(method). Check local Codex and server startup.",
                    stderr: process.stderrLines())
            }
            if case .line(.ended) = error { await process.shutdown(grace: .milliseconds(200)) }
            let detail: String =
                switch error {
                case .line(.ended): "Codex exited\(process.exitStatus.map { " with status \($0)" } ?? "")"
                case .line(let e): "\(e)"
                case .remote(let code, let message): "Codex answered with error \(code.map(String.init) ?? "?"): \(message)"
                case .serverRequest(let m): "Codex sent an unexpected request \(m)"
                case .badReply(let m): "Codex sent \(m)"
                }
            return VerifyFailure(
                kind, "\(method) failed: \(detail). Check Codex app-server compatibility.", stderr: process.stderrLines())
        }

        var results: [VerifyResult]
        sessions: do {
            let threadID: String
            // Which startup request is waiting, for the message when the budget runs out.
            let phase = StartupPhase()
            let ticker = progress.map { report in
                Task {
                    var waited = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled else { return }
                        waited += 10
                        report("Codex is still starting (\(phase.name), \(waited) s of at most \(Int((startupTimeout * WaitScale.current).seconds)) s).")
                    }
                }
            }
            defer { ticker?.cancel() }
            do {
                _ = try await rpc.request(
                    "initialize",
                    ["clientInfo": ["name": "ergon_verify", "version": "1"], "capabilities": ["experimentalApi": true]],
                    timeout: startupTimeout)
                try rpc.notify("initialized")
                phase.name = "thread/start, where Codex starts the app's server"
                let started = try await rpc.request(
                    "thread/start",
                    [
                        "ephemeral": true, "cwd": .string(home.plain(home.root)),
                        "sandbox": "read-only", "baseInstructions": "Local tool verification only.",
                    ], timeout: startupTimeout)
                ticker?.cancel()
                guard let id = started["thread"]?["id"]?.stringValue, !id.isEmpty else {
                    results = runner.failed(
                        cases, VerifyFailure(.codexFailed, "thread/start returned no thread id.", stderr: process.stderrLines()))
                    break sessions
                }
                threadID = id
            } catch {
                ticker?.cancel()
                results = runner.failed(cases, await failure(error, during: "Codex startup (\(phase.name))", budget: startupTimeout))
                break sessions
            }
            runner.startupMs = (clock.now - start).milliseconds

            let ready = clock.now
            let status: [String: JSON]
            do {
                status = try await rpc.request(
                    "mcpServerStatus/list", ["threadId": .string(threadID), "serverName": .string(codexServerName)])
            } catch {
                results = runner.failed(cases, await failure(error, during: "mcpServerStatus/list"))
                break sessions
            }
            guard let data = status["data"]?.arrayValue, data.count == 1, case .object(let server) = data[0],
                server["name"] == .string(codexServerName)
            else {
                results = runner.failed(
                    cases,
                    VerifyFailure(
                        .codexFailed, "mcpServerStatus/list did not return exactly the server under test.",
                        stderr: process.stderrLines()))
                break sessions
            }
            guard server["runtimeStatus"] == "connected", case .object(let tools) = server["tools"] ?? .null else {
                var detail = "status \(server["runtimeStatus"]?.compactText ?? "unknown")"
                for (key, value) in server.sorted(by: { $0.key < $1.key })
                where ["toolsError", "startupError", "error", "startupFailureReason", "startupState"].contains(key)
                    && value != .null
                {
                    detail += ", \(key) \(value.compactText)"
                }
                results = runner.failed(
                    cases,
                    VerifyFailure(
                        .serverFailedToStart,
                        "The server under test did not connect through Codex (\(detail)). Run it with direct verification to see its own stderr.",
                        stderr: process.stderrLines()))
                break sessions
            }
            runner.discoveryMs = (clock.now - ready).milliseconds

            results = []
            for c in cases {
                let result = await runner.run(c, tools: tools) { c async throws(VerifyFailure) in
                    try stillLive(liveCheck)
                    do throws(RPCError) {
                        return try await rpc.request(
                            "mcpServer/tool/call",
                            [
                                "threadId": .string(threadID), "server": .string(codexServerName),
                                "tool": .string(c.tool), "arguments": c.arguments,
                            ])
                    } catch {
                        if case .remote(let code, _) = error {
                            // The message can echo inputs, so only the code is reported.
                            throw VerifyFailure(
                                .toolError,
                                "The tool call failed with error \(code.map(String.init) ?? "?"). Check the input schema and provider availability.",
                                stderr: process.stderrLines())
                        }
                        throw await failure(error, during: "mcpServer/tool/call")
                    }
                }
                results.append(result)
            }
        }
        await process.shutdown()
        return results
    }
}

// MARK: - Direct path

/// The MCP revision the direct client asks for. Servers answer with the one they speak.
let directProtocolVersion = "2025-06-18"

struct DirectRun {
    var home: IsolatedHome
    var path: String
    var command: [String]
    var cases: [VerifyCase]
    var repeatCount: Int
    var timeout: Duration
    var liveCheck: (@Sendable () -> Bool)?
    var correlation: String?

    func run() async -> [VerifyResult] {
        var runner = CaseRunner(
            client: .direct, codexVersion: nil, command: command, repeatCount: repeatCount, warnings: [])
        let clock = ContinuousClock()
        let start = clock.now
        let process = LineProcess(
            executable: URL(filePath: command[0]), arguments: Array(command.dropFirst()),
            environment: home.serverEnvironment(path: path), directory: home.root)
        do {
            try process.start()
        } catch {
            return runner.failed(cases, VerifyFailure(.serverFailedToStart, "The server could not be launched: \(error)."))
        }
        let rpc = RPC(process: process, timeout: timeout, jsonrpc: true, answerServerRequests: true)

        func failure(_ error: RPCError, during method: String, kind: VerifyFailure.Kind) async -> VerifyFailure {
            switch error {
            case .line(.timeout):
                await process.shutdown(grace: .zero)
                return VerifyFailure(
                    .timeout, "Timed out after \(Int(timeout.seconds)) seconds during \(method).",
                    stderr: process.stderrLines())
            case .line(.ended), .line(.write):
                await process.shutdown(grace: .milliseconds(200))
                let status = process.exitStatus.map { " with status \($0)" } ?? ""
                return VerifyFailure(kind, "The server exited\(status) during \(method).", stderr: process.stderrLines())
            case .line(let e):
                return VerifyFailure(.protocolError, "\(method): \(e).", stderr: process.stderrLines())
            case .remote(let code, let message):
                return VerifyFailure(
                    kind == .serverFailedToStart ? .serverFailedToStart : .protocolError,
                    "\(method) returned error \(code.map(String.init) ?? "?"): \(message)", stderr: process.stderrLines())
            case .serverRequest(let m):
                return VerifyFailure(.protocolError, "Unexpected server request \(m).", stderr: process.stderrLines())
            case .badReply(let m):
                return VerifyFailure(.protocolError, "\(method): the server sent \(m).", stderr: process.stderrLines())
            }
        }

        var results: [VerifyResult]
        session: do {
            do {
                let initialized = try await rpc.request(
                    "initialize",
                    [
                        "protocolVersion": .string(directProtocolVersion), "capabilities": [:],
                        "clientInfo": ["name": "ergon_verify", "version": "1"],
                    ])
                if initialized["protocolVersion"]?.stringValue == nil {
                    runner.warnings.append("The server's initialize result has no protocolVersion.")
                }
                try rpc.notify("notifications/initialized")
            } catch {
                results = runner.failed(cases, await failure(error, during: "initialize", kind: .serverFailedToStart))
                break session
            }
            runner.startupMs = (clock.now - start).milliseconds

            let ready = clock.now
            var tools: [String: JSON] = [:]
            var cursor: JSON = .null
            do {
                for _ in 0..<20 {
                    let page = try await rpc.request(
                        "tools/list", cursor == .null ? .object([:]) : .object(["cursor": cursor]))
                    for tool in page["tools"]?.arrayValue ?? [] {
                        if let name = tool["name"]?.stringValue { tools[name] = tool }
                    }
                    guard let next = page["nextCursor"], next != .null else { break }
                    cursor = next
                }
            } catch {
                results = runner.failed(cases, await failure(error, during: "tools/list", kind: .protocolError))
                break session
            }
            runner.discoveryMs = (clock.now - ready).milliseconds

            results = []
            for c in cases {
                let result = await runner.run(c, tools: tools) { c async throws(VerifyFailure) in
                    try stillLive(liveCheck)
                    do throws(RPCError) {
                        return try await rpc.request("tools/call", .object(directCall(c, correlation: correlation)))
                    } catch {
                        if case .remote(let code, _) = error {
                            throw VerifyFailure(
                                .toolError,
                                "tools/call failed with error \(code.map(String.init) ?? "?"). Check the input schema.",
                                stderr: process.stderrLines())
                        }
                        throw await failure(error, during: "tools/call", kind: .protocolError)
                    }
                }
                results.append(result)
            }
        }
        await process.shutdown()
        return results
    }
}

/// ERGON_TIMEOUT_SCALE multiplies every wait for a server's answer. Unset, the waits are as
/// written. CI sets it: a hosted runner with three cores that builds and tests at once can take
/// longer to start a process than a developer's Mac takes for the whole check.
enum WaitScale {
    static var current: Int {
        guard let text = ProcessInfo.processInfo.environment["ERGON_TIMEOUT_SCALE"], let scale = Int(text), (1...20).contains(scale) else { return 1 }
        return scale
    }
}

/// The line of a process's standard error that says why it stopped.
enum CrashReason {
    static let marks = ["Fatal error:", "*** Terminating app due to uncaught exception", "Precondition failed:", "Assertion failed:",
                        "Thread 1: Fatal error", "terminating with uncaught exception", "Swift runtime failure:", "dyld[", "Could not cast value"]

    static func find(in lines: [String]) -> String? {
        lines.first { line in marks.contains { line.contains($0) } }.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// The startup request a Codex run is waiting on, read by its progress lines.
final class StartupPhase: @unchecked Sendable {
    private let lock = NSLock()
    private var value = "initialize"
    var name: String {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// The file name of an app's live socket, by the rule in ErgonMCP's `LiveSocket.path`:
/// `<name>-<key>.sock`, where the key is the first eight hex digits of the SHA-256 of the app
/// executable's path with links resolved. The key keeps two copies of an app with one name apart,
/// so a scratch copy or a debug build is never taken for the installed app.
public enum LiveSocketName {
    /// The name part: ASCII letters, digits, `-`, `_` and `.`, at most 40, or `app`.
    public static func safe(_ app: String) -> String {
        let safe = app.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        return safe.isEmpty ? "app" : String(safe.prefix(40))
    }

    public static func key(forExecutable path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return SHA256.hash(data: Data(resolved.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func file(app: String, binary: String) -> String {
        safe(app) + "-" + key(forExecutable: binary) + ".sock"
    }

    /// True when `file` is a live socket of some copy of `app`: the name, a key, the suffix.
    public static func isSocket(_ file: String, of app: String) -> Bool {
        let prefix = safe(app) + "-"
        guard file.hasPrefix(prefix), file.hasSuffix(".sock") else { return false }
        let key = file.dropFirst(prefix.count).dropLast(".sock".count)
        return key.count == 8 && key.allSatisfy(\.isHexDigit)
    }
}

/// The folder a running app's live socket folder is under: ERGON_SOCKET_DIR when a test run
/// moved it, else this user's temporary folder. The app's `mcp` entry gets it as TMPDIR, which
/// puts an entry built before ERGON_SOCKET_DIR existed in the same place.
public func liveSocketBase(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    environment["ERGON_SOCKET_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSTemporaryDirectory()
}

/// Text an app or a tool wrote, safe to print on a terminal: control and invisible format
/// characters (escape sequences, bidirectional overrides) become spaces. `keeping` lets a
/// caller keep line breaks and tabs in text it laid out itself.
public func printable(_ text: String, keeping: Set<Character> = []) -> String {
    String(text.map { character -> Character in
        if keeping.contains(character) { return character }
        let hidden = character.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse: return true
            default: return false
            }
        }
        return hidden ? " " : character
    })
}

/// Asked right before each call of a live check. Starting Codex can take minutes; if the app
/// quit meanwhile, its entry could answer a read from a second process and pass for the app.
func stillLive(_ check: (@Sendable () -> Bool)?) throws(VerifyFailure) {
    if let check, !check() {
        throw VerifyFailure(.appNotRunning, "The app stopped listening before this call, so nothing was called.")
    }
}

/// The params of a direct `tools/call`. A live check tags each call, so the receipts the
/// running app writes for it can be told apart from a client's.
func directCall(_ c: VerifyCase, correlation: String?) -> [String: JSON] {
    var params: [String: JSON] = ["name": .string(c.tool), "arguments": c.arguments]
    if let correlation { params["_meta"] = .object(["dev.ergon/correlationId": .string(correlation)]) }
    return params
}

/// One id for every call of one `ergon verify --live` run.
public func verifyCorrelation() -> String { "ergon-verify-" + UUID().uuidString.prefix(8).lowercased() }
