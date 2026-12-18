import Foundation

/// What `ergon.json` says about one write, for checking against what the built app serves.
public struct WriteExpectation: Sendable, Equatable {
    public enum Repeats: String, Sendable, Codable { case window, exactlyOnce, repeatable }

    public var tool: String
    /// Arguments for the probe call: the recorded example's, or an empty object.
    public var arguments: JSON
    /// The write also asks for Touch ID or the password.
    public var strong: Bool
    public var repeats: Repeats
    /// The recorded result of an approved run, for `--live`.
    public var expected: JSON?

    public init(tool: String, arguments: JSON = .object([:]), strong: Bool = false, repeats: Repeats = .window, expected: JSON? = nil) {
        self.tool = tool
        self.arguments = arguments
        self.strong = strong
        self.repeats = repeats
        self.expected = expected
    }
}

/// The outcome of checking one write.
public struct WriteCheckResult: Codable, Sendable {
    public var tool: String
    public var verified: Bool
    /// What was checked and held, one sentence each.
    public var checks: [String]
    public var failure: VerifyFailure?
    public var warnings: [String]
}

/// Checks every write without running any of them.
///
/// The server is launched like `verifyDirect` launches it: an isolated home and `ERGON_LOCAL=1`,
/// so it never reaches the user's running app. In that state an Ergon app must list its writes
/// and refuse each call before anything runs. For each expected write this checks that
///
/// 1. it is listed and annotated as a write, not as a read,
/// 2. the rules it states in `_meta["dev.ergon/write"]` match `ergon.json`,
/// 3. calling it is refused with the code `app_not_running`.
///
/// A write that answers the probe with a result is a failure: it ran with no app and no approval.
/// Any listed write that `ergon.json` does not know is reported too. `reads` are the tools the
/// manifest selects as reads; one of them listed as a write, or the reverse, fails.
public func verifyWritesClosed(
    command: [String], writes: [WriteExpectation], reads: Set<String> = [], timeout: Duration = .seconds(30)
) async throws -> [WriteCheckResult] {
    try validate(
        command: command, cases: writes.map { VerifyCase(tool: $0.tool, arguments: $0.arguments, expected: .null) },
        repeatCount: 0)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let home: IsolatedHome
    do {
        home = try IsolatedHome.create(command: command)
    } catch {
        throw VerifyFailure(.invalidInput, "Cannot create a temporary directory for the server.")
    }
    defer { try? home.remove() }
    let session = WriteSession(
        command: command, environment: home.serverEnvironment(path: path), directory: home.root, timeout: timeout)
    return await session.run(writes) { rpc, tools, fail in
        var results: [WriteCheckResult] = []
        for write in writes {
            var result = WriteCheckResult(tool: write.tool, verified: false, checks: [], failure: nil, warnings: [])
            if let failure = listingFailure(write, tools: tools) {
                result.failure = failure
                results.append(result)
                continue
            }
            result.checks.append("listed as a write with the rules ergon.json records")
            let reply: [String: JSON]
            do throws(RPCError) {
                reply = try await rpc.request("tools/call", ["name": .string(write.tool), "arguments": write.arguments])
            } catch {
                result.failure = await fail(error, "tools/call")
                results.append(result)
                continue
            }
            let code = errorCode(reply)
            if reply["isError"] != .bool(true) {
                result.failure = VerifyFailure(
                    .writeContract,
                    "\(write.tool) answered with a result while the app was closed and nobody approved. A write must never run from the `mcp` process on its own.")
            } else if code != "app_not_running" {
                result.failure = VerifyFailure(
                    .writeContract,
                    "\(write.tool) was refused, but with \(code.map { "the code \($0)" } ?? "no error code") instead of app_not_running. "
                        + "Rebuild the app against the current ErgonMCP.")
            } else {
                result.checks.append("refused with app_not_running while the app is closed")
                result.verified = true
            }
            results.append(result)
        }
        // A write the manifest does not know, or a manifest read served as a write.
        let known = Set(writes.map(\.tool))
        for (name, descriptor) in tools.sorted(by: { $0.key < $1.key }) where !known.contains(name) {
            guard descriptor["annotations"]?["readOnlyHint"] != .bool(true) else { continue }
            let why = reads.contains(name)
                ? "ergon.json selects \(name) as a read, but the app serves it as a write."
                : "The app serves a write named \(name) that ergon.json does not list. Run `ergon generate` and rebuild."
            results.append(
                WriteCheckResult(
                    tool: name, verified: false, checks: [], failure: VerifyFailure(.writeContract, why), warnings: []))
        }
        return results
    }
}

/// Where a check's own `mcp` process writes receipts: a new folder under the temporary
/// directory, or under the app's container when the app is sandboxed and can write nowhere else.
/// nil when the caller already chose a folder with `ERGON_RECEIPTS_DIR`.
func checkReceiptsFolder(
    command: [String], environment: [String: String], temporary: URL = FileManager.default.temporaryDirectory
) -> URL? {
    if let chosen = environment["ERGON_RECEIPTS_DIR"], !chosen.isEmpty { return nil }
    let base = command.first.flatMap { IsolatedHome.sandboxTemporary(for: $0) } ?? temporary
    return base.appending(path: "ergon-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
}

/// Walks each write through the real flow in the running app, with the developer at the prompt.
///
/// The server is launched with the caller's own environment, so `<App> mcp` relays to the open
/// app. For each write, `ask` tells the developer what to press, and the reply must match:
/// Deny gives the code `denied`; Approve gives the recorded result; the same call again is a
/// `duplicate` without a new prompt, unless the write is repeatable. Writes without a recorded
/// example are skipped with a warning, because their result cannot be compared.
///
/// This changes the app's real data, once per write. It never approves anything itself.
public func verifyWritesLive(
    command: [String], writes: [WriteExpectation], app: String, timeout: Duration = .seconds(330),
    ask: @escaping @Sendable (String) -> Void
) async throws -> [WriteCheckResult] {
    try validate(
        command: command, cases: writes.map { VerifyCase(tool: $0.tool, arguments: $0.arguments, expected: .null) },
        repeatCount: 0)
    var environment = ProcessInfo.processInfo.environment
    environment["ERGON_LOCAL"] = nil
    // The `mcp` process this starts keeps its own receipt log. A check is not real use, so that
    // log goes to a folder removed afterwards. The open app's own log is the app's and stays.
    let receipts = checkReceiptsFolder(command: command, environment: environment)
    if let receipts { environment["ERGON_RECEIPTS_DIR"] = receipts.path(percentEncoded: false) }
    defer { if let receipts { try? FileManager.default.removeItem(at: receipts) } }
    let session = WriteSession(
        command: command, environment: environment, directory: URL(filePath: FileManager.default.currentDirectoryPath),
        timeout: timeout)
    return await session.run(writes) { rpc, tools, fail in
        var results: [WriteCheckResult] = []
        for write in writes {
            var result = WriteCheckResult(tool: write.tool, verified: false, checks: [], failure: nil, warnings: [])
            defer { results.append(result) }
            if let failure = listingFailure(write, tools: tools) {
                result.failure = failure
                continue
            }
            guard let expected = write.expected else {
                result.warnings.append(
                    "No recorded example, so nothing to compare. Record one with `ergon add <id> --write --example '{...}' --expect '<result>'`.")
                continue
            }
            func call() async -> [String: JSON]? {
                do throws(RPCError) {
                    return try await rpc.request("tools/call", ["name": .string(write.tool), "arguments": write.arguments])
                } catch {
                    result.failure = await fail(error, "tools/call")
                    return nil
                }
            }
            func expectCode(_ reply: [String: JSON], _ wanted: String, _ step: String) -> Bool {
                let code = errorCode(reply)
                if code == "app_not_running" {
                    result.failure = VerifyFailure(.writeContract, "\(app) is not running. Open it, then run this again.")
                    return false
                }
                guard reply["isError"] == .bool(true), code == wanted else {
                    let got = reply["isError"] == .bool(true) ? "the code \(code ?? "none")" : "a result"
                    result.failure = VerifyFailure(.writeContract, "\(step): expected the code \(wanted), got \(got).")
                    return false
                }
                return true
            }

            ask("\(write.tool) 1/2: \(app) is asking. Press Deny.")
            guard let denied = await call(), expectCode(denied, "denied", "After Deny") else { continue }
            result.checks.append("Deny refuses with the code denied")

            ask("\(write.tool) 2/2: \(app) is asking again. Press Approve"
                + (write.strong ? ", then answer Touch ID or the password." : "."))
            guard let approved = await call() else { continue }
            if approved["isError"] == .bool(true) {
                _ = expectCode(approved, "", "After Approve")
                continue
            }
            if let mismatch = writeMismatch(approved, expected: expected) {
                result.failure = mismatch
                continue
            }
            result.checks.append("Approve runs it and returns the recorded result")

            if write.repeats != .repeatable {
                guard let again = await call(), expectCode(again, "duplicate", "The same call again") else { continue }
                result.checks.append("the same call again is a duplicate, with no new prompt")
            }
            result.verified = true
        }
        return results
    }
}

// MARK: - Shared

func errorCode(_ reply: [String: JSON]) -> String? {
    reply["_meta"]?["dev.ergon/error"]?["code"]?.stringValue
}

/// Why the listing of `write` does not match the manifest, or nil.
func listingFailure(_ write: WriteExpectation, tools: [String: JSON]) -> VerifyFailure? {
    guard let descriptor = tools[write.tool] else {
        let listed = tools.keys.sorted()
        return VerifyFailure(
            .toolNotListed,
            "Write \(write.tool) is not listed. Listed tools: \(listed.isEmpty ? "none" : listed.joined(separator: ", ")).")
    }
    guard descriptor["annotations"]?["readOnlyHint"] == .bool(false) else {
        return VerifyFailure(
            .writeContract,
            "\(write.tool) is a write in ergon.json, but the app lists it as read-only, so a client may call it without telling the user. Run `ergon generate` and rebuild.")
    }
    guard let rules = descriptor["_meta"]?["dev.ergon/write"]?.objectValue else {
        return VerifyFailure(
            .writeContract,
            "\(write.tool) states no rules in _meta[\"dev.ergon/write\"]. The app was built against an older ErgonMCP; rebuild it.")
    }
    let approval = write.strong ? "deviceOwner" : "prompt"
    guard rules["approval"]?.stringValue == approval else {
        return VerifyFailure(
            .writeContract,
            "\(write.tool) is \(write.strong ? "" : "not ")marked strong in ergon.json, but the app serves approval \"\(rules["approval"]?.stringValue ?? "none")\". Run `ergon generate` and rebuild.")
    }
    guard rules["duplicates"]?.stringValue == write.repeats.rawValue else {
        return VerifyFailure(
            .writeContract,
            "\(write.tool) should treat repeats as \(write.repeats.rawValue), but the app serves \"\(rules["duplicates"]?.stringValue ?? "none")\". Run `ergon generate` and rebuild.")
    }
    return nil
}

/// A write returns text. A recorded string is compared with it as it is, anything else as JSON.
func writeMismatch(_ reply: [String: JSON], expected: JSON) -> VerifyFailure? {
    let texts = (reply["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
    guard texts.count == 1 else {
        return VerifyFailure(.missingStructuredContent, "The write returned \(texts.count) text items, expected one.")
    }
    let actual: JSON
    if case .string = expected {
        actual = .string(texts[0])
    } else if let parsed = try? JSON.parse(texts[0]) {
        actual = parsed
    } else {
        actual = .string(texts[0])
    }
    guard let mismatch = compareJSON(expected: expected, actual: actual) else { return nil }
    return VerifyFailure(mismatch.isTypeMismatch ? .wrongType : .wrongValue, mismatch.description, mismatch: mismatch)
}

/// One stdio session: start, initialize, list, then the caller's checks.
struct WriteSession {
    var command: [String]
    var environment: [String: String]
    var directory: URL
    var timeout: Duration

    typealias Fail = (RPCError, String) async -> VerifyFailure

    func run(
        _ writes: [WriteExpectation],
        _ body: (RPC, [String: JSON], Fail) async -> [WriteCheckResult]
    ) async -> [WriteCheckResult] {
        func all(_ failure: VerifyFailure) -> [WriteCheckResult] {
            writes.map { WriteCheckResult(tool: $0.tool, verified: false, checks: [], failure: failure, warnings: []) }
        }
        let process = LineProcess(
            executable: URL(filePath: command[0]), arguments: Array(command.dropFirst()), environment: environment,
            directory: directory)
        do {
            try process.start()
        } catch {
            return all(VerifyFailure(.serverFailedToStart, "The server could not be launched: \(error)."))
        }
        let rpc = RPC(process: process, timeout: timeout, jsonrpc: true, answerServerRequests: true)
        let seconds = Int(timeout.seconds)
        let fail: Fail = { error, method in
            switch error {
            case .line(.timeout):
                await process.shutdown(grace: .zero)
                return VerifyFailure(
                    .timeout, "Timed out after \(seconds) seconds during \(method).", stderr: process.stderrLines())
            case .line(.ended), .line(.write):
                await process.shutdown(grace: .milliseconds(200))
                let status = process.exitStatus.map { " with status \($0)" } ?? ""
                return VerifyFailure(
                    .serverFailedToStart, "The server exited\(status) during \(method).", stderr: process.stderrLines())
            case .line(let e):
                return VerifyFailure(.protocolError, "\(method): \(e).", stderr: process.stderrLines())
            case .remote(let code, let message):
                return VerifyFailure(
                    .protocolError, "\(method) returned error \(code.map(String.init) ?? "?"): \(message)",
                    stderr: process.stderrLines())
            case .serverRequest(let m):
                return VerifyFailure(.protocolError, "Unexpected server request \(m).", stderr: process.stderrLines())
            case .badReply(let m):
                return VerifyFailure(.protocolError, "\(method): the server sent \(m).", stderr: process.stderrLines())
            }
        }
        var tools: [String: JSON] = [:]
        do throws(RPCError) {
            _ = try await rpc.request(
                "initialize",
                [
                    "protocolVersion": .string(directProtocolVersion), "capabilities": [:],
                    "clientInfo": ["name": "ergon_verify", "version": "1"],
                ])
            try rpc.notify("notifications/initialized")
            var cursor: JSON = .null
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
            let failure = await fail(error, "initialize or tools/list")
            await process.shutdown()
            return all(failure)
        }
        let results = await body(rpc, tools, fail)
        await process.shutdown()
        return results
    }
}
