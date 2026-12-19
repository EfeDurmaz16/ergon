@_exported import ErgonCore
import Foundation

/// The client a write is being confirmed for, readable from inside `confirmWrite`.
public enum MCPCaller {
    /// `clientInfo.name` as the client stated it in `initialize`, or nil when it never said.
    /// The client chooses this text, so show it as a claim, never as proof of who is asking.
    @TaskLocal public static var name: String?
}

/// The other writes waiting behind the one the app is asking about, readable from inside
/// `confirmWrite` as ``current``. A prompt can show ``waiting`` and offer ``denyAll()``.
@MainActor
public final class PendingWrites {
    /// The line of the server whose write is being confirmed in this task.
    @TaskLocal public static var current: PendingWrites?

    /// Requests waiting their turn, not counting the one being asked about.
    public fileprivate(set) var waiting = 0 {
        didSet { if waiting != oldValue { changed?() } }
    }
    /// Called when ``waiting`` changes, so an open prompt can show the new number.
    public var changed: (@MainActor () -> Void)?
    fileprivate var denyEverything: @MainActor () -> Void = {}
    /// True once the request being asked about has run out of time. A prompt with its own timer
    /// sets it before it answers `false`, so the server records "expired" and not "denied"; the
    /// server sets it when its own timer ends first, so the prompt can tell the person.
    public var expired = false

    /// Deny the write being asked about and every write waiting behind it. None of them runs,
    /// and the waiting ones are never shown. Requests that arrive later are asked as usual.
    public func denyAll() { denyEverything() }
}

/// Stable codes for a failed `tools/call`, sent as `_meta["dev.ergon/error"].code` next to
/// `isError: true`. The text in `content` is for people and models and may change; the code is
/// for client code and will not. A tool's own ``ToolRefusal`` can add codes beyond these.
enum ToolErrorCode: String, Sendable, CaseIterable {
    /// The app is closed, and this call needs it open.
    case appNotRunning = "app_not_running"
    /// The arguments do not match the schema, or the tool's own check refused them.
    case inputRejected = "input_rejected"
    /// The user said no, or the client went away while the prompt was open.
    case denied
    /// Nobody answered the prompt in time, so the write was denied.
    case approvalTimeout = "approval_timeout"
    /// The user approved in the app, but Touch ID or the password did not succeed.
    case strongAuthFailed = "strong_auth_failed"
    /// The same write already ran. It was not run again.
    case duplicate
    /// An earlier run of the same write never recorded how it ended. Check the app.
    case unresolved
    /// Another write is waiting for a decision. Retry after it is decided.
    case writePending = "write_pending"
    /// The client closed its input before the write started.
    case clientClosed = "client_closed"
    /// The user approved, but the app's state changed meanwhile, so nothing ran.
    case contextChanged = "context_changed"
    /// The tool ran and failed. By contract it changed nothing.
    case toolFailed = "tool_failed"
    /// The outcome could not be recorded or read back. Check the app before retrying.
    case unverified
    /// The user turned AI access, or this tool, off in the app's settings. Do not retry; the
    /// text says where the switch is.
    case accessOff = "access_off"
    /// The user paused AI access to the app. Do not retry until they resume it.
    case paused
    /// Too many calls in a short time. Retry after `retryAfterSeconds`.
    case rateLimited = "rate_limited"
}

/// The host chooses the tools and owns all write confirmations. One server can answer several
/// peers, each through its own ``Session``; at most one write waits for a decision at a time.
@MainActor
public final class MCPServer {
    /// Why a set of tools cannot be served. Thrown when the server is made.
    public enum ConfigurationError: Error, Equatable {
        /// The chosen names are empty, name a tool that does not exist, or list one tool as both a read and a write.
        case invalidSelection
        /// The tool cannot be served: its effect does not match how it was listed, its name or input
        /// schema is not one a client can use, or its result did not match its output schema. The
        /// value is its name.
        case unsupportedTool(String)
    }

    /// One connected peer: its handshake, its name and whether it still sends.
    @MainActor
    public final class Session {
        fileprivate enum Handshake { case new, initializing, ready }
        fileprivate var handshake = Handshake.new
        /// Set when the peer stops sending. Queued reads are still answered, but no new write
        /// starts, because nobody may be left to receive its result.
        package var inputClosed = false
        /// True while a write from this peer waits for its decision or runs.
        package fileprivate(set) var writing = false
        /// `clientInfo.name` from the peer's `initialize`, exactly as the peer stated it.
        public fileprivate(set) var clientName: String?
        /// This peer's own allowances. See ``CallLimits``.
        fileprivate var readBucket: CallBucket?
        fileprivate var writeBucket: CallBucket?

        /// A peer that has not said hello yet.
        public init() {}
    }

    /// The session ``handle(_:)`` uses: the one peer on stdio.
    private var stdio = Session()
    /// How long a write waits for the host's answer, and then for the device owner, before it
    /// is denied. This holds even when the host's `confirmWrite` never returns.
    public var approvalTimeout: Duration = .seconds(300)
    /// How often clients may call. Set it before serving.
    public var limits = CallLimits.standard {
        didSet { (sharedReads, sharedWrites) = (nil, nil) }
    }
    /// The clock the limits use. Tests replace it.
    package var now: () -> Date = { Date() }
    /// What all clients together have left.
    private var sharedReads: CallBucket?
    private var sharedWrites: CallBucket?
    private let runtime: ActionRuntime
    private let tools: [ActionRuntime.Action]
    private let confirmWrite: @MainActor @Sendable (Approval) async -> Bool
    private let deviceOwner: DeviceOwnerCheck
    /// True while a write from any peer waits for its decision or runs.
    package private(set) var writing = false
    /// The writes waiting behind the one being decided. See ``PendingWrites``.
    let pendingWrites = PendingWrites()
    /// How many writes may wait. One more is refused with `write_pending`.
    public var maximumWaitingWrites = 8
    private enum Turn { case go, deniedWithAll, left }
    private var waiters: [(ticket: UInt64, continuation: CheckedContinuation<Turn, Never>)] = []
    private var lastTicket: UInt64 = 0
    /// The question on screen, for ``PendingWrites/denyAll()``.
    private var asking: Question?
    /// The stdio peer stopped sending. See ``Session/inputClosed``.
    package var inputClosed: Bool {
        get { stdio.inputClosed }
        set { stdio.inputClosed = newValue }
    }
    /// When set, every tool call fails with this text before anything runs. The `mcp` relay
    /// uses it when the app it fronts is not running.
    package var unavailableMessage: String?
    /// When set, writes stay listed but every write call fails with this text before anything
    /// runs, while reads are served. The `mcp` relay uses it to serve reads while the app is closed.
    package var writesUnavailableMessage: String?
    /// When set, this process is not the running app: a tool marked
    /// ``DynamicTool/runningAppOnly()`` stays listed, and every call to it fails with this text
    /// before anything of the tool runs. The `mcp` relay sets it while the app is closed.
    package var appClosedMessage: String?
    /// The app's name, for messages a client shows its user.
    let appName: String
    /// Where the user's own choices live. See ``AccessSettings``.
    let accessDirectory: URL
    private let modern = "2026-07-28"
    private let legacy = "2025-11-25"
    /// The Ergon SDK version, also sent as `_meta["dev.ergon/sdk"]` so tooling can detect mismatches.
    public nonisolated static let sdkVersion = "0.1.0"
    private let info: JSONValue
    /// The name given at init, also `serverInfo.name`.
    package let name: String
    private let sdk: JSONValue = .object(["version": .string(MCPServer.sdkVersion)])
    /// What this app is, in a sentence or two, for a model that has never seen it. Setting it
    /// turns on one MCP resource, `ergon://<app>/about`, that holds this text and the list of
    /// exposed actions with their rules. nil, the default, leaves resources off. Developer text
    /// only: never put user data here, because any connected client can read it with nobody asked.
    public var about: String?
    private var features: JSONValue {
        var features: [String: JSONValue] = ["tools": .object([:])]
        if AboutResource.summary(about) != nil { features["resources"] = .object([:]) }
        return .object(features)
    }

    /// Publish selected reads. Nothing outside `names` can be listed or called.
    /// Receipts keep keyed digests of arguments and results unless `receiptContent` is `.full`.
    public convenience init(
        name: String = "ergon", actions: [DynamicTool], exposing names: Set<String>, receiptsURL: URL,
        receiptContent: ReceiptContent = .digests
    ) throws {
        try self.init(
            name: name, actions: actions, exposing: names, allowingWrites: [], receiptsURL: receiptsURL,
            receiptContent: receiptContent
        ) { _ in false }
    }

    /// Confirm each staged write out of band. Never take the decision from the MCP peer.
    /// `name` is reported as `serverInfo.name`, so a client can tell apps apart.
    public init(
        name: String = "ergon", actions: [DynamicTool], exposing reads: Set<String>,
        allowingWrites writes: Set<String>, receiptsURL: URL, receiptContent: ReceiptContent = .digests,
        deviceOwner: DeviceOwnerCheck = .localAuthentication,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool
    ) throws {
        self.deviceOwner = deviceOwner
        info = .object(["name": .string(name), "version": .string(MCPServer.sdkVersion)])
        self.name = name
        self.confirmWrite = confirmWrite
        appName = name
        accessDirectory = receiptsURL.deletingLastPathComponent()
        guard reads.isDisjoint(with: writes) else { throw ConfigurationError.invalidSelection }
        let names = reads.union(writes)
        // Validate every registered action first, so a duplicate name cannot widen the selection.
        let catalog = try ActionRuntime.describe(actions)
        tools = catalog.filter { names.contains($0.name) }.sorted { $0.name < $1.name }
        guard !names.isEmpty, tools.count == names.count else { throw ConfigurationError.invalidSelection }
        for tool in tools {
            guard tool.effect == (writes.contains(tool.name) ? .irreversible : .read),
                tool.name.wholeMatch(of: /[A-Za-z0-9_.-]{1,128}/) != nil,
                InputValidation.supports(tool.inputSchema)
            else { throw ConfigurationError.unsupportedTool(tool.name) }
        }
        // An app's logs share their duplicate rules: the app and a client's own `mcp` process
        // each write one, and which process gets which file changes from launch to launch.
        runtime = try ActionRuntime(
            actions: actions.filter { names.contains($0.name) }, receiptsURL: receiptsURL, content: receiptContent,
            sharedLogs: ReceiptStore.isAppLog(receiptsURL.lastPathComponent))
    }

    /// Record that the person took back the write with receipt `id` themselves, from the app's
    /// history or its Edit menu, after the app has done (or tried) the undo. Nobody is asked: it
    /// is the person's own action. Writes one `undone` receipt whose `undoOf` is `id`. `failure`
    /// says why the undo did not happen, or is nil when it did. Throws when `id` is not the
    /// receipt of a write that ran in this log.
    @discardableResult
    public func recordUndo(of id: UUID, failure: String? = nil) async throws -> Receipt {
        guard let receipt = await runtime.receipts().last(where: { $0.id == id }) else { throw ErgonError.unknownApproval }
        return try await runtime.recordUndo(of: receipt, failure: failure)
    }

    /// Forget the legacy handshake, for a new peer on stdio.
    func resetSession() {
        stdio = Session()
    }

    /// Pass one JSON-RPC line at a time. Notifications do not produce responses.
    public func handle(_ line: String) async -> String? {
        await handle(line, session: stdio)
    }

    /// Like ``handle(_:)`` for one of several peers. Give each connection its own session.
    public func handle(_ line: String, session: Session) async -> String? {
        let value = JSONValue(jsonString: line)
        // 2026-07-28 has no handshake: a client says who it is on each request. Like the name in
        // `initialize`, this is the client's own claim.
        if case .object(let request)? = value, case .object(let params)? = request["params"],
            case .object(let meta)? = params["_meta"], meta[Self.versionField] != nil,
            case .object(let client)? = meta["io.modelcontextprotocol/clientInfo"],
            let name = client["name"]?.stringValue, !name.isEmpty
        {
            session.clientName = name
        }
        // Every receipt this request writes names the client, as the client named itself,
        // and, for a call that carries one, its correlation id.
        return await ReceiptClient.$name.withValue(Self.receiptName(session.clientName)) {
            await ReceiptCorrelation.$id.withValue(Self.correlation(in: value)) {
                await respond(value, session: session)
            }
        }
    }

    /// A valid `_meta["dev.ergon/correlationId"]` of a `tools/call`, or nil. An invalid one is
    /// refused in ``respond(_:session:)`` before anything runs.
    /// Takes the request already parsed by ``handle(_:session:)``, so a line is parsed once.
    static func correlation(in value: JSONValue?) -> String? {
        guard case .object(let request)? = value, request["method"] == .string("tools/call"),
            case .object(let params)? = request["params"], case .object(let meta)? = params["_meta"],
            let id = meta[correlationField]?.stringValue, ReceiptCorrelation.isValid(id)
        else { return nil }
        return id
    }

    /// One line, no invisible characters, at most 64 characters, or nil when there is no name.
    static func receiptName(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let line = name.map { $0.isNewline || $0 == "\t" ? " " : $0 }
        return String(PreviewText.visible(String(line)).prefix(64))
    }

    private nonisolated static let versionField = "io.modelcontextprotocol/protocolVersion"

    private func respond(_ value: JSONValue?, session: Session) async -> String? {
        guard let value else { return failure(.null, -32700, "Parse error") }
        guard case .object(let request) = value, request["jsonrpc"] == .string("2.0"),
            let method = request["method"]?.stringValue
        else {
            return failure(.null, -32600, "Invalid request")
        }
        guard let id = request["id"] else {
            if method == "notifications/initialized", session.handshake == .initializing { session.handshake = .ready }
            return nil
        }
        switch id {
        case .string: break
        case .number(let n) where abs(n) <= 9_007_199_254_740_991 && n.rounded() == n: break
        default: return failure(.null, -32600, "Invalid request ID")
        }
        guard case .object(let params) = request["params"] ?? .object([:]),
            case .object(let meta) = params["_meta"] ?? .object([:])
        else {
            return failure(id, -32602, "Invalid params")
        }
        let version = meta[Self.versionField]
        let versions: JSONValue = .array([.string(modern), .string(legacy)])
        var result: [String: JSONValue] = [:]
        if let version {
            guard version == .string(modern) else {
                return failure(
                    id, -32022, "Unsupported protocol version",
                    data: .object(["supported": versions, "requested": version]))
            }
            guard case .object = meta["io.modelcontextprotocol/clientCapabilities"] else {
                return failure(id, -32602, "Missing client capabilities")
            }
            result["resultType"] = .string("complete")
            result["_meta"] = .object(["io.modelcontextprotocol/serverInfo": info, "dev.ergon/sdk": sdk])
            if ["server/discover", "tools/list", "resources/list", "resources/templates/list", "resources/read"].contains(method) {
                result["ttlMs"] = .number(0)
                result["cacheScope"] = .string("private")
            }
        } else if meta["io.modelcontextprotocol/clientCapabilities"] != nil || meta["io.modelcontextprotocol/clientInfo"] != nil {
            // The per-request fields of 2026-07-28 without the one that is required. Other keys
            // under that prefix exist in 2025-11-25 too, so they decide nothing.
            return failure(id, -32602, "Missing \(Self.versionField)")
        } else if method == "initialize" {
            guard session.handshake == .new, params["protocolVersion"]?.stringValue != nil,
                case .object = params["capabilities"], case .object(let client) = params["clientInfo"],
                let clientName = client["name"]?.stringValue, client["version"]?.stringValue != nil
            else {
                return failure(id, -32602, "Invalid initialization")
            }
            session.handshake = .initializing
            session.clientName = clientName
            return success(
                id,
                [
                    "protocolVersion": .string(legacy), "capabilities": features, "serverInfo": info,
                    "_meta": .object(["dev.ergon/sdk": sdk]),
                ])
        } else if method == "ping" {
            return success(id, [:])
        } else if session.handshake != .ready {
            return failure(id, -32002, "Server not initialized")
        }

        // Read on every request, so a switch the user flips applies to a client that is already connected.
        let access = AccessSettings.load(from: accessDirectory)
        switch method {
        case "server/discover" where version != nil:
            result["supportedVersions"] = versions
            result["capabilities"] = features
        case "tools/list":
            guard params["cursor"] == nil else { return failure(id, -32602, "Invalid cursor") }
            result["tools"] = .array(tools.filter { access.allows($0.name) }.map(Self.describe))
        case "tools/call":
            guard let name = params["name"]?.stringValue, let tool = tools.first(where: { $0.name == name }) else {
                return failure(id, -32602, "Unknown tool")
            }
            guard case .object(let arguments) = params["arguments"] ?? .object([:]) else {
                return failure(id, -32602, "Expected an arguments object")
            }
            if let sent = meta[Self.correlationField], !(sent.stringValue.map(ReceiptCorrelation.isValid) ?? false) {
                return failure(id, -32602, "Invalid \(Self.correlationField): send 1 to 128 visible ASCII characters")
            }
            // A malformed write is a client bug. Say so before anything else is decided or counted.
            var clientKey: String?
            if tool.effect == .irreversible {
                guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }) else {
                    return failure(id, -32602, "Unexpected write parameters")
                }
                if let sent = meta[Self.idempotencyKeyField] {
                    // A key is a short opaque token. Anything else is a client bug, so say so.
                    guard let key = sent.stringValue, (1...128).contains(key.utf8.count),
                        key.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
                    else {
                        return failure(
                            id, -32602, "Invalid \(Self.idempotencyKeyField): send 1 to 128 visible ASCII characters")
                    }
                    clientKey = key
                }
            }
            let text: String
            var problem: Problem?
            var pageNote: String?
            if let refusal = accessRefusal(name, access) {
                // The user turned this off in the app's settings. Its own code, so a client does not
                // ask again as it might after a refused prompt.
                problem = Problem(.accessOff)
                text = refusal
            } else if AIPause.isPaused(in: accessDirectory) {
                problem = Problem(.paused)
                text = "AI access to \(appName) is paused. Resume it in \(appName), then try again."
            } else if let unavailableMessage {
                problem = Problem(.appNotRunning)
                text = unavailableMessage
            } else if tool.effect == .irreversible, let writesUnavailableMessage {
                problem = Problem(.appNotRunning)
                text = writesUnavailableMessage
            } else if tool.needsRunningApp, let appClosedMessage {
                problem = Problem(.appNotRunning)
                text = appClosedMessage
            } else if let violation = InputValidation.violation(arguments, schema: tool.inputSchema) {
                problem = Problem(.inputRejected)
                text = "Arguments do not match the tool schema: " + violation
            // Counted last, so only a call that would otherwise run uses up the allowance.
            } else if let wait = rateWait(write: tool.effect == .irreversible, session: session) {
                let seconds = max(1, Int(wait.rounded(.up)))
                problem = Problem(.rateLimited, ["retryAfterSeconds": .number(Double(seconds))])
                text = "\(appName) is getting calls too fast. Try again in \(seconds) \(seconds == 1 ? "second" : "seconds")."
            } else if tool.effect == .irreversible {
                (text, problem) = await write(tool, arguments: .object(arguments), clientKey: clientKey, session: session)
            } else {
                do {
                    let pages = ResultPage.Recorder()
                    let output = try await ResultPage.$recorder.withValue(pages) {
                        try await runtime.invoke(named: name, argumentsJSON: JSONValue.object(arguments).jsonString)
                    }
                    if let page = pages.info {
                        var fields: [String: JSONValue] = [
                            "total": .number(Double(page.total)), "offset": .number(Double(page.offset)),
                            "returned": .number(Double(page.returned)),
                        ]
                        if let next = page.nextOffset { fields["nextOffset"] = .number(Double(next)) }
                        result["_meta"] = .object([Self.pageField: .object(fields)])
                        pageNote = page.note
                    }
                    if let schema = tool.outputSchema, Self.supportsOutput(schema) {
                        guard let value = Self.structuredValue(output, schema: schema) else {
                            throw ConfigurationError.unsupportedTool(name)
                        }
                        result["structuredContent"] = .object(["value": value])
                    }
                    text = output
                } catch let refusal as any ToolRefusal {
                    problem = Problem(refusal)
                    text = refusal.reason
                } catch {
                    problem = Problem(.toolFailed)
                    text = "Tool call failed."
                }
            }
            if let problem {
                result["isError"] = .bool(true)
                var resultMeta: [String: JSONValue] = [:]
                if case .object(let existing)? = result["_meta"] { resultMeta = existing }
                var detail = problem.detail
                detail["code"] = .string(problem.code)
                resultMeta[Self.errorField] = .object(detail)
                result["_meta"] = .object(resultMeta)
            }
            var content: [JSONValue] = [.object(["type": .string("text"), "text": .string(text)])]
            // A second block, so the first stays the value as JSON for clients that parse it.
            if let pageNote { content.append(.object(["type": .string("text"), "text": .string(pageNote)])) }
            result["content"] = .array(content)
        case "resources/list", "resources/templates/list", "resources/read":
            // Off unless the developer wrote a summary. Then exactly one resource exists.
            guard let summary = AboutResource.summary(about) else { return failure(id, -32601, "Method not found") }
            let uri = AboutResource.uri(app: appName)
            if method == "resources/read" {
                guard params["uri"] == .string(uri) else {
                    // The newer revision names Invalid Params for this; the older one has its own code.
                    return failure(
                        id, version == nil ? -32002 : -32602, "Resource not found",
                        data: params["uri"]?.stringValue.map { .object(["uri": .string(String($0.prefix(200)))]) })
                }
                let text = AboutResource.text(
                    app: appName, summary: summary, tools: tools, access: access,
                    writesClosed: unavailableMessage != nil || writesUnavailableMessage != nil)
                result["contents"] = .array([
                    .object(["uri": .string(uri), "mimeType": .string(AboutResource.mimeType), "text": .string(text)])
                ])
            } else {
                guard params["cursor"] == nil else { return failure(id, -32602, "Invalid cursor") }
                if method == "resources/templates/list" {
                    result["resourceTemplates"] = .array([])
                } else {
                    result["resources"] = .array([
                        .object([
                            "uri": .string(uri), "name": .string("about"), "title": .string("About \(appName)"),
                            "description": .string("What \(appName) is and what it lets an agent do."),
                            "mimeType": .string(AboutResource.mimeType),
                        ])
                    ])
                }
            }
        default: return failure(id, -32601, "Method not found")
        }
        return success(id, result)
    }

    /// `_meta` key of a write call's optional client key. See ``ActionRuntime/stage(named:argumentsJSON:clientKey:)``.
    public nonisolated static let idempotencyKeyField = "dev.ergon/idempotencyKey"
    /// `_meta` key of a call's optional correlation id: one id for every call of one client turn,
    /// written into each receipt the call produces, in whichever app it runs.
    public nonisolated static let correlationField = "dev.ergon/correlationId"
    /// `_meta` key of a paged collection result: `total`, `offset`, `returned` and, when more
    /// remain, `nextOffset`. See ``ResultPage``.
    nonisolated static let pageField = "dev.ergon/page"
    /// `_meta` key of a failed call's ``ToolErrorCode``.
    nonisolated static let errorField = "dev.ergon/error"
    /// `_meta` key on a listed write: how it is approved and when a repeat counts as a duplicate.
    nonisolated static let writeField = "dev.ergon/write"
    /// `_meta` key on a listed tool that only the running app serves: `true`. With the app closed
    /// a call to it fails with `app_not_running`. See ``DynamicTool/runningAppOnly()``.
    nonisolated static let needsAppField = "dev.ergon/needsApp"

    /// Seconds this call has to wait, or nil when it may go ahead, in which case it is counted
    /// against the peer and against the app's total.
    private func rateWait(write: Bool, session: Session) -> Double? {
        guard let rate = write ? limits.writes : limits.reads else { return nil }
        let now = now()
        var own = (write ? session.writeBucket : session.readBucket) ?? CallBucket(rate, now: now)
        var shared = (write ? sharedWrites : sharedReads) ?? CallBucket(rate, factor: CallLimits.sharedFactor, now: now)
        let waits = [own.wait(now: now), shared.wait(now: now)].compactMap { $0 }
        if waits.isEmpty {
            own.take()
            shared.take()
        }
        if write { (session.writeBucket, sharedWrites) = (own, shared) } else { (session.readBucket, sharedReads) = (own, shared) }
        return waits.max()
    }

    /// Why a call failed, for `_meta["dev.ergon/error"]`.
    private struct Problem {
        let code: String
        var detail: [String: JSONValue] = [:]

        init(_ code: ToolErrorCode, _ detail: [String: JSONValue] = [:]) {
            self.code = code.rawValue
            self.detail = detail
        }

        init(_ refusal: any ToolRefusal) { code = refusal.safeCode }
    }

    private static func writeRules(_ tool: ActionRuntime.Action) -> JSONValue {
        var rules: [String: JSONValue] = [
            "approval": .string(tool.approval == .deviceOwner ? "deviceOwner" : "prompt")
        ]
        switch tool.duplicates {
        case .within(let seconds):
            rules["duplicates"] = .string("window")
            rules["windowSeconds"] = .number(seconds)
            rules["clientKey"] = .bool(true)
        case .exactlyOnce: rules["duplicates"] = .string("exactlyOnce")
        case .repeatable: rules["duplicates"] = .string("repeatable")
        }
        return .object(rules)
    }

    // A root object works with both revisions. Keep text for older clients and all writes.
    private static func describe(_ tool: ActionRuntime.Action) -> JSONValue {
        var description: [String: JSONValue] = [
            "name": .string(tool.name),
            "description": .string(
                tool.approval == .deviceOwner
                    ? tool.description + " Each call needs the user's approval in the app and then Touch ID or the account password."
                    : tool.description),
            "inputSchema": tool.inputSchema,
            "annotations": .object(
                tool.effect == .read
                    ? ["readOnlyHint": .bool(true)]
                    : [
                        "readOnlyHint": .bool(false), "destructiveHint": .bool(true), "idempotentHint": .bool(false),
                    ]),
        ]
        var meta: [String: JSONValue] = [:]
        if tool.effect == .irreversible { meta[writeField] = writeRules(tool) }
        // Says so in the list, so a client can tell the user to open the app before it calls.
        if tool.needsRunningApp { meta[needsAppField] = .bool(true) }
        if !meta.isEmpty { description["_meta"] = .object(meta) }
        if tool.effect == .read, let schema = tool.outputSchema, supportsOutput(schema) {
            description["outputSchema"] = .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("value")]), "properties": .object(["value": schema]),
            ])
        }
        return .object(description)
    }

    // Results are checked before they leave, so publish only schemas this file can check:
    // scalars, arrays of them, and objects of those nested a few levels deep, any of them nullable.
    private static func supportsOutput(_ schema: JSONValue, depth: Int = 0) -> Bool {
        guard case .object(let fields) = schema, let (type, _) = outputType(fields["type"]) else { return false }
        switch type {
        case "string", "boolean", "integer", "number":
            return fields.count == 1
        case "array":
            guard fields.count == 2, let item = fields["items"] else { return false }
            return supportsOutput(item, depth: depth)
        case "object":
            guard depth < 6, Set(fields.keys) == ["type", "properties", "required", "additionalProperties"],
                fields["additionalProperties"] == .bool(false), case .object(let properties) = fields["properties"],
                case .array(let required) = fields["required"]
            else { return false }
            let names = required.compactMap(\.stringValue)
            return names.count == required.count && Set(names).count == names.count
                && Set(names).isSubset(of: properties.keys)
                && properties.allSatisfy { isValidName($0.key) && supportsOutput($0.value, depth: depth + 1) }
        default:
            return false
        }
    }

    /// A type name, or a type name and "null" in either order.
    private static func outputType(_ value: JSONValue?) -> (String, nullable: Bool)? {
        switch value {
        case .string(let type)?: return (type, false)
        case .array(let types)? where types.count == 2 && types.contains(.string("null")):
            guard let type = types.first(where: { $0 != .string("null") })?.stringValue else { return nil }
            return (type, true)
        default: return nil
        }
    }

    private static func structuredValue(_ text: String, schema: JSONValue) -> JSONValue? {
        guard case .object(let fields) = schema else { return nil }
        if fields["type"] == .string("string") { return .string(text) }
        func matches(_ value: JSONValue, _ schema: JSONValue) -> Bool {
            guard case .object(let fields) = schema, let (type, nullable) = outputType(fields["type"]) else {
                return false
            }
            switch (type, value) {
            case (_, .null): return nullable
            case ("integer", .number(let n)): return Int.decodeActionInput(.number(n)) != nil
            case ("number", .number(let n)): return n.isFinite
            case ("boolean", .bool), ("string", .string): return true
            case ("array", .array(let values)):
                guard let item = fields["items"] else { return false }
                return values.allSatisfy { matches($0, item) }
            case ("object", .object(let object)):
                guard case .object(let properties) = fields["properties"],
                    case .array(let required) = fields["required"],
                    required.allSatisfy({ object.keys.contains($0.stringValue ?? "") })
                else { return false }
                return object.allSatisfy { key, value in properties[key].map { matches(value, $0) } ?? false }
            default: return false
            }
        }
        guard let value = JSONValue(jsonString: text), matches(value, schema) else { return nil }
        return value
    }

    private func write(
        _ tool: ActionRuntime.Action, arguments: JSONValue, clientKey: String?, session: Session
    ) async -> (text: String, problem: Problem?) {
        let name = tool.name
        // MainActor can be reentered while the host is presenting its confirmation UI, by this
        // peer or by another one. One prompt at a time: the second write is told to come back.
        guard !session.inputClosed else {
            return ("The client closed its input. Write not run.", Problem(.clientClosed))
        }
        session.writing = true
        defer { session.writing = false }
        if writing {
            // One prompt at a time. This write waits in line; its preview is made when its turn
            // comes, so it shows the app as it is then.
            guard waiters.count < maximumWaitingWrites else {
                let count = waiters.count
                return (
                    "\(count) other \(count == 1 ? "write is" : "writes are") already waiting for a decision in \(self.name). "
                        + "Try again once they are decided.",
                    Problem(.writePending)
                )
            }
            lastTicket += 1
            let ticket = lastTicket
            let turn = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    waiters.append((ticket, continuation))
                    pendingWrites.waiting = waiters.count
                }
            } onCancel: {
                Task { @MainActor in self.leave(ticket) }
            }
            switch turn {
            case .go: break
            case .left:
                return ("The client went away while its write was waiting. Write not run.", Problem(.denied))
            case .deniedWithAll:
                // Receipted like any denial. It never held the turn, so it does not pass it on.
                if let action = try? await runtime.stage(named: name, argumentsJSON: arguments.jsonString, clientKey: clientKey) {
                    _ = try? await runtime.deny(action.id)
                }
                return ("Write denied by host, with the other waiting requests.", Problem(.denied))
            }
        } else {
            writing = true
        }
        // Hand the turn to the next in line, or free it.
        defer {
            if waiters.isEmpty {
                writing = false
            } else {
                let next = waiters.removeFirst()
                pendingWrites.waiting = waiters.count
                next.continuation.resume(returning: .go)
            }
        }
        do {
            let action: Approval
            do {
                action = try await runtime.stage(named: name, argumentsJSON: arguments.jsonString, clientKey: clientKey)
            } catch ActionRuntime.InvocationError.alreadyCompleted {
                // Do not prompt again or leak the old result.
                var detail: [String: JSONValue] = [:]
                if case .within(let seconds) = tool.duplicates, clientKey == nil { detail["windowSeconds"] = .number(seconds) }
                return (
                    "Duplicate write. The same call already ran recently, so it was not run again."
                        + (clientKey == nil && detail["windowSeconds"] != nil
                            ? " If repeating this call is normal for \(name), its developer can mark it repeatable (ergon add --write --repeatable)." : ""),
                    Problem(.duplicate, detail)
                )
            } catch ActionRuntime.InvocationError.unresolved {
                return ("Previous write unresolved. No new execution.", Problem(.unresolved))
            } catch ErgonError.corruptReceiptLog(let detail) {
                return (
                    "\(self.name) cannot tell whether this write already ran: \(detail). Write not run.",
                    Problem(.unverified)
                )
            } catch let refusal as any ToolRefusal {
                var problem = Problem(refusal)
                problem.detail["stage"] = .string("refused")
                return (refusal.reason, problem)
            }
            switch await decide(action, strong: tool.approval == .deviceOwner, session: session) {
            case .approved: break
            case .denied:
                try await runtime.deny(action.id)
                return ("Write denied by host.", Problem(.denied))
            case .timedOut:
                try await runtime.expire(action.id)
                let seconds = max(1, Int(approvalTimeout.components.seconds))
                return (
                    "Nobody answered in \(self.name) within \(seconds) seconds. Write denied.",
                    Problem(.approvalTimeout)
                )
            case .ownerFailed:
                try await runtime.deny(action.id)
                return (
                    "Approved in \(self.name), but Touch ID or the password did not succeed. Write not run.",
                    Problem(.strongAuthFailed)
                )
            }
            // Three ways an approved write can end without its result, told apart in words and
            // in `stage`: the app's check refused after the approval and nothing ran (`not_run`),
            // the write refused on purpose, which by contract changes nothing (`not_run`), or the
            // app's own code ran and failed, which may have changed something (`ran`).
            let notRun: [String: JSONValue] = ["stage": .string("not_run")]
            let ran: [String: JSONValue] = ["stage": .string("ran")]
            let receipt: Receipt
            let output: String?
            let failure: (any ToolRefusal)?
            do {
                (receipt, output, failure) = try await runtime.approveReportingFailure(action.id)
            } catch let rejected as InputRejected {
                // The app's own check passed before the prompt and fails now: its state changed.
                return ("Approved, but not run: " + rejected.reason, Problem(.contextChanged, notRun))
            } catch let refusal as any ToolRefusal {
                var problem = Problem(refusal)
                problem.detail = notRun
                return ("Approved, but not run: " + refusal.reason, problem)
            }
            if let failure = failure as? ToolFailure {
                // What the app's code threw, as `ToolFailure.report` allows it to be told.
                var problem = Problem(failure)
                problem.detail = ran
                return ("Approved and run in \(self.name), but it failed: " + failure.reason, problem)
            } else if let rejected = failure as? InputRejected {
                return ("Approved, but not run: " + rejected.reason, Problem(.contextChanged, notRun))
            } else if let failure {
                var problem = Problem(failure)
                problem.detail = notRun
                return ("Approved, but not run: " + failure.reason, problem)
            }
            guard case .success = receipt.outcome, let output else {
                return ("Approved and run in \(self.name), but it failed. \(self.name) gave no reason to pass on.", Problem(.toolFailed, ran))
            }
            return (output, nil)
        } catch {
            for action in runtime.pendingApprovals { _ = try? await runtime.deny(action.id) }
            return ("Write outcome could not be verified.", Problem(.unverified))
        }
    }

    /// A waiting client went away: give up its place.
    private func leave(_ ticket: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.ticket == ticket }) else { return }
        let waiter = waiters.remove(at: index)
        pendingWrites.waiting = waiters.count
        waiter.continuation.resume(returning: .left)
    }

    private func denyAllPending() {
        let waiting = waiters
        waiters = []
        pendingWrites.waiting = 0
        for waiter in waiting { waiter.continuation.resume(returning: .deniedWithAll) }
        asking?.work?.cancel()
        asking?.finish(false)
    }

    private enum Decision { case approved, denied, timedOut, ownerFailed }

    /// Ask the host, then the device owner if the tool needs one. A tool that requires the device
    /// owner asks for Touch ID or the password after the host approves: Accessibility can press
    /// the host's button, not the system's prompt.
    private func decide(_ action: Approval, strong: Bool, session: Session) async -> Decision {
        guard !Task.isCancelled else { return .denied }
        let confirm = confirmWrite
        pendingWrites.denyEverything = { [weak self] in self?.denyAllPending() }
        pendingWrites.expired = false
        let line = pendingWrites
        let host = await MCPCaller.$name.withValue(session.clientName) {
            await PendingWrites.$current.withValue(line) {
                await answer(deniable: true) { await confirm(action) }
            }
        }
        // A prompt that is gone must not be told about later changes.
        pendingWrites.changed = nil
        guard let host else { return .timedOut }
        // The prompt's own timer ended first: nobody said no.
        if !host, line.expired, !Task.isCancelled { return .timedOut }
        guard host, !Task.isCancelled else { return .denied }
        guard strong else { return .approved }
        let check = deviceOwner
        let reason = Self.ownerReason(action)
        guard let owner = await answer({ await check.confirm(reason) }) else { return .timedOut }
        if Task.isCancelled { return .denied }
        return owner ? .approved : .ownerFailed
    }

    /// One pending question: the first of its answer and the timeout wins.
    @MainActor private final class Question {
        var continuation: CheckedContinuation<Bool?, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?

        func finish(_ answer: Bool?) {
            guard let continuation else { return }
            self.continuation = nil
            timer?.cancel()
            continuation.resume(returning: answer)
        }
    }

    /// The question's answer, or nil when `approvalTimeout` passed first. The question runs in
    /// its own task, so a host that never answers and ignores cancellation cannot hold the write
    /// open: the timeout answers for it, and a late answer is dropped.
    private func answer(deniable: Bool = false, _ question: @escaping @MainActor @Sendable () async -> Bool) async -> Bool? {
        let pending = Question()
        let timeout = approvalTimeout
        if deniable { asking = pending }
        defer { if asking === pending { asking = nil } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending.continuation = continuation
                pending.work = Task { @MainActor in
                    let answer = await question()
                    pending.finish(answer)
                }
                pending.timer = Task { @MainActor in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    if deniable { self.pendingWrites.expired = true }
                    pending.work?.cancel()
                    pending.finish(nil)
                }
            }
        } onCancel: {
            // The client left. The host's prompt sees a cancelled task and closes.
            Task { @MainActor in pending.work?.cancel() }
        }
    }

    /// The text the system prompt shows under the app's name.
    private static func ownerReason(_ approval: Approval) -> String {
        let title = PreviewText.visible(approval.preview.title).prefix(120)
        return "approve \"\(title)\" for an AI client"
    }

    private func success(_ id: JSONValue, _ result: [String: JSONValue]) -> String {
        JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": .object(result)]).jsonString
    }

    private func failure(_ id: JSONValue, _ code: Double, _ message: String, data: JSONValue? = nil) -> String {
        var error: [String: JSONValue] = ["code": .number(code), "message": .string(message)]
        error["data"] = data
        return JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "error": .object(error)]).jsonString
    }
}
