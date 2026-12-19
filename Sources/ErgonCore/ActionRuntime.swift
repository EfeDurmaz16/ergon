import CryptoKit
import Foundation

/// Runs registered actions without a language model.
///
/// This is the part of Ergon an app can ship on macOS 14: reads execute and
/// leave an `autoRead` receipt, writes are staged as an ``Approval`` and run
/// only through ``approve(_:)``, and a write whose idempotency key already
/// succeeded or never resolved is refused before anyone is asked again. The
/// MCP server drives exactly this object, so the protocol path and the model
/// path share receipts, keys, and the exactly-once rule.
///
/// Reversible actions are rejected: running without asking is only honest
/// when an undo affordance exists, and this runtime has no user interface.
@MainActor
public final class ActionRuntime {
    /// A serializable description of one action. No callbacks.
    public struct Action: Sendable, Equatable {
        /// The tool name a client calls.
        public let name: String
        public let description: String
        /// JSON Schema for the arguments object.
        public let inputSchema: JSONValue
        /// Schema of a typed action's result. Legacy registrations omit it.
        public let outputSchema: JSONValue?
        /// Whether it only reads, or changes something.
        public let effect: DynamicTool.Effect
        /// How a write is approved.
        public let approval: DynamicTool.ApprovalPolicy
        /// When a write with the same arguments counts as a repeat.
        public let duplicates: DynamicTool.DuplicatePolicy
        /// See ``DynamicTool/runningAppOnly()``.
        public let needsRunningApp: Bool
    }

    /// Why a set of actions cannot be served. Thrown when the runtime is made, before any call.
    public enum ConfigurationError: Error, Equatable, Sendable {
        /// The tool name is not one a client can call. The value is the name.
        case invalidName(String)
        /// Two actions have this name.
        case duplicateAction(String)
        /// The action's argument schema is not valid. The value says what is wrong.
        case invalidSchema(String)
        /// Reversible actions need an undo surface this runtime does not have.
        case unsupportedEffect(String)
    }

    /// Why one call did not run.
    public enum InvocationError: Error, Equatable, Sendable {
        /// No action has this name.
        case unknownAction(String)
        /// ``ActionRuntime/invoke(named:argumentsJSON:)`` only runs reads.
        case notARead(String)
        /// ``ActionRuntime/stage(named:argumentsJSON:)`` only stages writes.
        case notAWrite(String)
        /// The arguments do not match the schema. The value says which and why.
        case invalidArguments(String)
        /// The same write already succeeded. It was not run or offered again.
        case alreadyCompleted(String)
        /// A previous run of the same write never recorded an outcome.
        case unresolved(String)
    }

    /// Registered actions in registration order.
    public let actions: [Action]
    /// Staged writes waiting for a decision.
    public private(set) var pendingApprovals: [Approval] = []
    /// The receipt log this runtime writes to.
    public let receiptsURL: URL

    private let tools: [String: DynamicTool]
    private let store: ReceiptStore
    private let content: ReceiptContent
    private var staged: [UUID: Staged] = [:]

    private struct Staged {
        let call: DynamicTool.Call
        /// Successes at or after this time make the same key a duplicate.
        let successSince: Date
        /// The client and turn of the request that staged the write. Its receipts carry these,
        /// whichever request later approves or denies it.
        let client: String?
        let correlation: String?
    }
    private let now: @Sendable () -> Date

    /// Validate actions without opening a receipt log. Names must be unique
    /// and every schema must be expressible exactly as JSON Schema.
    public static func describe(_ tools: [DynamicTool]) throws -> [Action] {
        var names = Set<String>()
        return try tools.map { tool in
            guard isValidName(tool.name) else { throw ConfigurationError.invalidName(tool.name) }
            guard names.insert(tool.name).inserted else { throw ConfigurationError.duplicateAction(tool.name) }
            guard tool.schema.isValid else { throw ConfigurationError.invalidSchema(tool.name) }
            return Action(
                name: tool.name, description: tool.description, inputSchema: tool.schema.jsonSchema,
                outputSchema: tool.outputSchema, effect: tool.effect, approval: tool.approval,
                duplicates: tool.duplicates, needsRunningApp: tool.needsRunningApp)
        }
    }

    /// - Parameter receiptsURL: the JSONL receipt log. One open store per
    ///   file per process, shared with ``Ergon`` if both run.
    /// - Parameter content: what the log keeps of arguments and results. `.digests` stores
    ///   keyed digests only, for apps whose data is private (clipboard, documents).
    public convenience init(actions tools: [DynamicTool], receiptsURL: URL, content: ReceiptContent = .full) throws {
        try self.init(actions: tools, receiptsURL: receiptsURL, content: content, now: { Date() })
    }

    /// `now` decides which earlier successes are inside a tool's duplicate window. Tests pass a clock.
    /// `sharedLogs`: the log is one of an app's receipt logs in one folder, and the duplicate
    /// rules count the writes in all of them. See `ReceiptStore.init(url:shared:)`.
    package init(
        actions tools: [DynamicTool], receiptsURL: URL, content: ReceiptContent = .full, sharedLogs: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.now = now
        self.content = content
        actions = try Self.describe(tools)
        if let reversible = tools.first(where: { $0.effect == .reversible }) {
            throw ConfigurationError.unsupportedEffect(reversible.name)
        }
        self.tools = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
        self.receiptsURL = receiptsURL
        store = try ReceiptStore(url: receiptsURL, shared: sharedLogs)
    }

    /// Run a read and record an `autoRead` receipt, success or failure.
    public func invoke(named name: String, argumentsJSON: String) async throws -> String {
        guard let tool = tools[name] else { throw InvocationError.unknownAction(name) }
        guard tool.effect == .read else { throw InvocationError.notARead(name) }
        let (arguments, json) = try Self.arguments(argumentsJSON, for: tool)
        let call = try tool.prepare(arguments)
        // Before anything runs: without the key a digest receipt cannot be written.
        let secret = try await secret()
        let start = ContinuousClock.now
        do {
            try await Self.runCheck(tool, arguments)
            let output = try await call.execute()
            await record(name, json, .success(output), latencyMS(since: start), secret)
            return output
        } catch {
            await record(name, json, .failure(String(describing: error)), latencyMS(since: start), secret)
            throw error
        }
    }

    /// Stage a write. Nothing runs until ``approve(_:)``.
    ///
    /// A write whose key already succeeded, or whose earlier run never
    /// recorded an outcome, is denied on the spot and throws, so the host
    /// never asks the user to confirm something that will not run.
    public func stage(named name: String, argumentsJSON: String) async throws -> Approval {
        try await stage(named: name, argumentsJSON: argumentsJSON, clientKey: nil)
    }

    /// Stage a write under a key the caller chose for this one operation.
    ///
    /// Two calls with the same `clientKey`, tool and arguments are one operation: the second is a
    /// duplicate for the life of the log, however much time passed. Calls with different keys are
    /// different operations, so the same arguments can run again inside the tool's duplicate
    /// window, each after its own approval. A tool marked ``DynamicTool/exactlyOnce()`` ignores the
    /// key, because its developer said the same arguments must never run twice, and a
    /// ``DynamicTool/repeatable()`` tool needs none.
    public func stage(named name: String, argumentsJSON: String, clientKey: String?) async throws -> Approval {
        guard let tool = tools[name] else { throw InvocationError.unknownAction(name) }
        guard tool.effect == .irreversible else { throw InvocationError.notAWrite(name) }
        let (arguments, json) = try Self.arguments(argumentsJSON, for: tool)
        let call = try tool.prepare(arguments)
        // Refused before anyone is asked. Nothing is staged, so nothing is receipted.
        try await Self.runCheck(tool, arguments)
        var scope: [String] = []
        let successSince: Date
        switch (tool.duplicates, clientKey) {
        case (.repeatable, _):
            // A fresh key per call: nothing earlier can match it.
            scope.append("once:" + UUID().uuidString)
            successSince = .distantPast
        case (.exactlyOnce, _):
            successSince = .distantPast
        case (.within, let clientKey?):
            scope.append("client:" + clientKey)
            successSince = .distantPast
        case (.within(let seconds), nil):
            successSince = now().addingTimeInterval(-seconds)
        }
        if let context = call.idempotencyScope { scope.append("context:" + context) }
        // No natural-language intent on this path, so the intent is empty. With plain receipts
        // and no scope the model engine derives the same key for invokeTool calls.
        let approval = Approval(
            id: UUID(), intent: "", toolName: name, preview: call.preview(), isReversible: false,
            argumentsJSON: json,
            idempotencyKey: IdempotencyKey.derive(
                intent: "", toolName: name, argumentsJSON: json, scope: scope, secret: try await secret()))
        staged[approval.id] = Staged(
            call: call, successSince: successSince, client: ReceiptClient.name, correlation: ReceiptCorrelation.id)
        pendingApprovals.append(approval)

        let prior: Receipt?
        let unresolved: Bool
        do {
            prior = try await store.successReceipt(for: approval.idempotencyKey)
            unresolved = try await store.hasUnresolvedPending(for: approval.idempotencyKey)
        } catch {
            // What already ran cannot be read. Nobody is asked and nothing runs.
            _ = try? consume(approval.id)
            throw error
        }
        if let prior, prior.timestamp >= successSince {
            try await deny(approval.id)
            throw InvocationError.alreadyCompleted(name)
        }
        if unresolved {
            try await deny(approval.id)
            throw InvocationError.unresolved(name)
        }
        return approval
    }

    /// Execute a staged write. Exactly-once, with the same rules as
    /// `Ergon.approve(_:)`: a key that already succeeded returns the prior
    /// receipt, an unresolved key throws, and a tool failure is a receipt.
    @discardableResult
    public func approve(_ id: UUID) async throws -> Receipt {
        try await run(id).receipt
    }

    /// Like ``approve(_:)``, and also hands back the handler's own result, which a
    /// `.digests` receipt does not keep. `nil` when nothing ran in this call.
    ///
    /// A ``ToolRefusal`` the tool threw while running is receipted as a failure and then
    /// rethrown, so the caller can report its code and sentence.
    package func approveReturningOutput(_ id: UUID) async throws -> (receipt: Receipt, output: String?) {
        let result = try await run(id)
        if let refusal = result.refusal { throw refusal }
        return (result.receipt, result.output)
    }

    /// Run an approved write and say how far it got.
    ///
    /// Throws when nothing ran: the app's check refused after the approval, or the log refused
    /// the call. Returns `failure` when the write's own code ran and threw a ``ToolRefusal``,
    /// and a receipt whose outcome is a failure with no `failure` when it threw anything else.
    /// A caller can then tell "approved but not run" from "ran and failed".
    public func approveReportingFailure(_ id: UUID) async throws -> (receipt: Receipt, output: String?, failure: (any ToolRefusal)?) {
        let result = try await run(id)
        return (result.receipt, result.output, result.refusal)
    }

    private func run(_ id: UUID) async throws -> (receipt: Receipt, output: String?, refusal: (any ToolRefusal)?) {
        let (approval, entry) = try consume(id)
        return try await Self.asStaged(entry) { try await self.run(approval, entry) }
    }

    /// Runs `body` with the client and turn the write was staged under, so its receipts name
    /// that request, not the one deciding it.
    private static func asStaged<T>(_ entry: Staged, _ body: () async throws -> T) async throws -> T {
        try await ReceiptClient.$name.withValue(entry.client) {
            try await ReceiptCorrelation.$id.withValue(entry.correlation) { try await body() }
        }
    }

    private func run(_ approval: Approval, _ entry: Staged) async throws -> (receipt: Receipt, output: String?, refusal: (any ToolRefusal)?) {
        let call = entry.call
        let secret = try await secret()
        // App state can change while the user decides. Check again before anything runs.
        if let tool = tools[approval.toolName] {
            do {
                try await Self.runCheck(tool, ToolArguments(jsonString: approval.argumentsJSON))
            } catch let rejected as any ToolRefusal {
                _ = try? await store.append(
                    intent: approval.intent, toolName: approval.toolName,
                    argumentsJSON: content.arguments(approval.argumentsJSON, secret: secret), idempotencyKey: nil,
                    decision: .refused, outcome: content.outcome(.failure(rejected.reason), secret: secret), latencyMS: 0)
                throw rejected
            }
        }
        let reservation: ReceiptStore.Reservation
        do {
            reservation = try await store.reserve(
                intent: approval.intent, toolName: approval.toolName, argumentsJSON: content.arguments(approval.argumentsJSON, secret: secret),
                idempotencyKey: approval.idempotencyKey, successSince: entry.successSince)
        } catch let error as ErgonError {
            _ = try? await store.append(
                intent: approval.intent, toolName: approval.toolName, argumentsJSON: content.arguments(approval.argumentsJSON, secret: secret),
                idempotencyKey: nil, decision: .refused, outcome: .failure(error.errorDescription ?? "refused"),
                latencyMS: 0)
            throw error
        }
        if case .alreadySucceeded(let prior) = reservation { return (prior, nil, nil) }

        let start = ContinuousClock.now
        let outcome: Receipt.Outcome
        var output: String?
        var refusal: (any ToolRefusal)?
        // The write says here whether it left an undo step; only a write that ran is believed.
        let undo = ReceiptUndo.Recorder()
        do {
            let text = try await ReceiptUndo.$recorder.withValue(undo) { try await call.execute() }
            output = text
            outcome = content.outcome(.success(text), secret: secret)
        } catch let refused as any ToolRefusal {
            // By contract a tool that throws made no change, so the key is free again.
            refusal = refused
            outcome = content.outcome(.failure(refused.reason), secret: secret)
        } catch {
            outcome = content.outcome(.failure(String(describing: error)), secret: secret)
        }
        let receipt = try await store.append(
            intent: approval.intent, toolName: approval.toolName, argumentsJSON: content.arguments(approval.argumentsJSON, secret: secret),
            idempotencyKey: approval.idempotencyKey, decision: .approved, outcome: outcome,
            latencyMS: latencyMS(since: start), undo: output == nil ? nil : undo.value?.undo,
            undoName: output == nil ? nil : undo.value?.name)
        if output != nil { undo.seal(receipt.id) }
        return (receipt, output, refusal)
    }

    /// Record that the person took back the write of `receipt` themselves, from the app's history
    /// or its Edit menu. It is their own action, so nobody is asked; the caller has already done
    /// (or tried) the undo. One `undone` line links to the write through ``Receipt/undoOf``.
    /// `failure` is why it could not be undone, or nil when it was.
    @discardableResult
    public func recordUndo(of receipt: Receipt, failure: String? = nil) async throws -> Receipt {
        guard receipt.decision == .approved || receipt.decision == .autoRun, case .success = receipt.outcome else {
            throw ErgonError.unknownApproval
        }
        return try await store.append(
            intent: receipt.intent, toolName: receipt.toolName, argumentsJSON: receipt.argumentsJSON,
            idempotencyKey: nil, decision: .undone,
            outcome: failure.map { .failure($0) } ?? .success(receipt.undoName ?? ""), latencyMS: 0, undoOf: receipt.id)
    }

    /// Reject a staged write. Nothing executes; the denial is receipted.
    @discardableResult
    public func deny(_ id: UUID) async throws -> Receipt {
        let (approval, entry) = try consume(id)
        return try await Self.asStaged(entry) {
            let secret = try await self.secret()
            return try await self.store.append(
                intent: approval.intent, toolName: approval.toolName,
                argumentsJSON: self.content.arguments(approval.argumentsJSON, secret: secret),
                idempotencyKey: approval.idempotencyKey, decision: .denied, outcome: .denied, latencyMS: 0)
        }
    }

    /// Give up on a staged write nobody answered in time. Nothing executes. The receipt says it
    /// expired (``Receipt/isExpired``), not that the person denied it.
    @discardableResult
    public func expire(_ id: UUID) async throws -> Receipt {
        let (approval, _) = try consume(id)
        let secret = try await secret()
        return try await store.append(
            intent: approval.intent, toolName: approval.toolName, argumentsJSON: content.arguments(approval.argumentsJSON, secret: secret),
            idempotencyKey: approval.idempotencyKey, decision: .denied, outcome: .failure(Receipt.expiredReason), latencyMS: 0)
    }

    /// The verified receipt trail, oldest first.
    public func receipts() async -> [Receipt] {
        await store.all()
    }

    /// The log's sealing key when receipts keep digests, and nil when they keep plain text.
    private func secret() async throws -> SymmetricKey? {
        content == .digests ? try await store.digestKey() : nil
    }

    // Consume the token before any suspension point, so a second approve or
    // deny racing this one gets unknownApproval instead of a second run.
    private func consume(_ id: UUID) throws -> (Approval, Staged) {
        guard let index = pendingApprovals.firstIndex(where: { $0.id == id }), let call = staged[id] else {
            throw ErgonError.unknownApproval
        }
        staged[id] = nil
        return (pendingApprovals.remove(at: index), call)
    }

    /// Runs the tool's own check. A ``ToolRefusal`` such as ``InputRejected`` passes through; any
    /// other error becomes a generic refusal, so an app's internal error text does not reach the client.
    private static func runCheck(_ tool: DynamicTool, _ arguments: ToolArguments) async throws {
        guard let check = tool.check else { return }
        do {
            try await check(ActionInputs(arguments: arguments))
        } catch let refusal as any ToolRefusal {
            throw refusal
        } catch {
            throw InputRejected("\(tool.name) refused these arguments.")
        }
    }

    private func record(
        _ name: String, _ json: String, _ outcome: Receipt.Outcome, _ latency: Int, _ secret: SymmetricKey?
    ) async {
        // Read receipts are observability: a full disk must not fail the read.
        _ = try? await store.append(
            intent: "", toolName: name, argumentsJSON: content.arguments(json, secret: secret), idempotencyKey: nil,
            decision: .autoRead, outcome: content.outcome(outcome, secret: secret), latencyMS: latency)
    }

    // Same rule as the model gate: an object becomes arguments, and only a
    // legacy action without a typed result tolerates a non-object.
    private static func arguments(_ raw: String, for tool: DynamicTool) throws -> (ToolArguments, String) {
        let value = JSONValue(jsonString: raw)
        if case .object(let fields)? = value { return (ToolArguments(fields), JSONValue.object(fields).jsonString) }
        guard tool.outputSchema == nil else { throw InvocationError.invalidArguments(tool.name) }
        return (ToolArguments([:]), value?.jsonString ?? raw)
    }
}
