import Foundation

/// One call as `ergon log` shows it. It never holds the call's arguments or result.
public struct LogEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case read
        case write
    }

    public enum Result: String, Codable, Sendable, CaseIterable {
        /// A read, or a reversible write that ran without asking, finished.
        case ran
        /// The user approved a write and it finished.
        case approved
        /// The user rejected the write, or Ergon denied it before asking. Nothing ran.
        case denied
        /// Nobody answered before the approval timed out. Nothing ran, and nobody said no.
        case expired
        /// Approved, but Ergon refused to run it (an earlier run of the same call is unresolved,
        /// or the app's check rejected it at approval time).
        case notRun
        /// The tool threw. By contract that means it changed nothing.
        case failed
        /// Approved and started, but no outcome was ever recorded: the process stopped mid-call.
        /// Ergon refuses to run that exact call again.
        case interrupted
        /// The user undid an action that ran without asking.
        case undone

        /// How the table writes it.
        public var label: String {
            self == .notRun ? "not run" : rawValue
        }
    }

    /// When the receipt was written. For a call that ran, that is when it finished.
    public var time: Date
    public var tool: String
    public var kind: Kind
    public var result: Result
    public var latencyMS: Int
    /// Last path component of the log the entry came from.
    public var file: String
    /// The name the calling client gave for itself. Its own claim, not proof. nil when it gave
    /// none, for a call made inside the app, and for receipts written before the field existed.
    public var client: String?
    /// The id the client gave to every call of one turn, the same in each app's log. nil when
    /// it sent none.
    public var correlation: String?
    /// For an approved write that ran: "registered" when it left a step the person can undo from
    /// the Edit menu, "nothing" when it left none. nil when not known and for every other call.
    public var undo: String?
    /// The Edit menu name of that step.
    public var undoName: String?
    /// The receipt id of this call, and for an undone line the id of the write taken back.
    public var id: UUID?
    public var undoOf: UUID?

    public init(
        time: Date, tool: String, kind: Kind, result: Result, latencyMS: Int, file: String, client: String? = nil,
        correlation: String? = nil, undo: String? = nil, undoName: String? = nil, id: UUID? = nil, undoOf: UUID? = nil
    ) {
        self.undo = undo
        self.undoName = undoName
        self.id = id
        self.undoOf = undoOf
        self.client = client
        self.correlation = correlation
        self.time = time
        self.tool = tool
        self.kind = kind
        self.result = result
        self.latencyMS = latencyMS
        self.file = file
    }
}

/// Whether one log file's hash chain holds.
public enum ChainStatus: Sendable, Equatable {
    /// Every line links to the one before it and matches its hash, and the head anchor agrees.
    case verified
    /// Line `line` (1-based) does not decode, was edited, or does not link to the line before it.
    /// Only the receipts before it are read.
    case broken(line: Int, reason: String)
    /// The sidecar head counted `anchored` receipts. If that is more than the `found` receipts in
    /// the log, trailing receipts were deleted. Otherwise receipt `anchored` is not the one the
    /// head recorded, so receipts were rewritten. Every receipt in the log is still read.
    case headMismatch(anchored: Int, found: Int)

    /// One line of plain text, without the file name.
    public var summary: String {
        switch self {
        case .verified:
            return "chain verified"
        case let .broken(line, reason):
            return "chain broken at line \(line): \(reason). Only the receipts before it are shown"
        case let .headMismatch(anchored, found) where anchored > found:
            return "the head anchor counts \(anchored) receipts but the log has \(found): trailing receipts were deleted"
        case let .headMismatch(anchored, _):
            return "the head anchor disagrees with receipt \(anchored): receipts were rewritten"
        }
    }
}

extension ChainStatus: Codable {
    private enum CodingKeys: String, CodingKey {
        case state, line, reason, anchored, found
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .verified:
            try container.encode("verified", forKey: .state)
        case let .broken(line, reason):
            try container.encode("broken", forKey: .state)
            try container.encode(line, forKey: .line)
            try container.encode(reason, forKey: .reason)
        case let .headMismatch(anchored, found):
            try container.encode("headMismatch", forKey: .state)
            try container.encode(anchored, forKey: .anchored)
            try container.encode(found, forKey: .found)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .state) {
        case "verified":
            self = .verified
        case "broken":
            self = .broken(line: try container.decode(Int.self, forKey: .line),
                           reason: try container.decode(String.self, forKey: .reason))
        case "headMismatch":
            self = .headMismatch(anchored: try container.decode(Int.self, forKey: .anchored),
                                 found: try container.decode(Int.self, forKey: .found))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .state, in: container,
                                                   debugDescription: "unknown chain state \(other)")
        }
    }
}

/// One receipt log file in the folder.
public struct FileStatus: Codable, Sendable, Equatable {
    /// Last path component, such as `receipts.jsonl` or `receipts-4821.jsonl`.
    public var name: String
    /// Receipts read from the file. With a broken chain, only those before the break.
    public var receipts: Int
    public var chain: ChainStatus
    /// The last line had no newline: an append that never finished. The store drops it on its
    /// next open, so it is not tampering, and nothing ran on its behalf.
    public var ignoredTornLine: Bool

    public init(name: String, receipts: Int, chain: ChainStatus, ignoredTornLine: Bool) {
        self.name = name
        self.receipts = receipts
        self.chain = chain
        self.ignoredTornLine = ignoredTornLine
    }
}

/// What `ergon log` reads from one app's receipt folder.
public struct LogReport: Codable, Sendable, Equatable {
    public var directory: String
    /// `receipts.jsonl` first, then `receipts-<pid>.jsonl` files by name.
    public var files: [FileStatus]
    /// Oldest first, merged across files by time.
    public var entries: [LogEntry]

    public init(directory: String, files: [FileStatus], entries: [LogEntry]) {
        self.directory = directory
        self.files = files
        self.entries = entries
    }

    /// True when every file's chain verifies.
    public var verified: Bool {
        files.allSatisfy { $0.chain == .verified }
    }
}

enum Summarizer {
    /// Turns one file's receipts into entries. A pending marker is dropped when a later terminal
    /// receipt with the same decision and idempotency key exists in the same file: that receipt is
    /// the call. A marker with nothing after it is an interrupted call.
    static func entries(_ receipts: [MirrorReceipt], file: String) -> [LogEntry] {
        struct Reservation: Hashable {
            let decision: MirrorReceipt.Decision
            let key: String
        }
        var lastTerminal: [Reservation: Int] = [:]
        for (index, receipt) in receipts.enumerated() where receipt.outcome != .pending {
            guard let key = receipt.idempotencyKey else { continue }
            lastTerminal[Reservation(decision: receipt.decision, key: key)] = index
        }
        return receipts.enumerated().compactMap { index, receipt in
            if receipt.outcome == .pending, let key = receipt.idempotencyKey,
               let resolved = lastTerminal[Reservation(decision: receipt.decision, key: key)], resolved > index {
                return nil
            }
            return LogEntry(time: receipt.timestamp, tool: receipt.toolName,
                            kind: receipt.decision == .autoRead ? .read : .write,
                            result: result(receipt), latencyMS: receipt.latencyMS, file: file, client: receipt.client,
                            correlation: receipt.correlation?.id, undo: receipt.undo, undoName: receipt.undoName,
                            id: receipt.id, undoOf: receipt.undoOf)
        }
    }

    static func result(_ receipt: MirrorReceipt) -> LogEntry.Result {
        switch (receipt.decision, receipt.outcome) {
        case (.denied, .failure(MirrorReceipt.expiredReason)): return .expired
        case (.denied, _), (_, .denied): return .denied
        case (.refused, _): return .notRun
        case (_, .pending): return .interrupted
        case (_, .failure): return .failed
        case (.approved, .success): return .approved
        case (.autoRead, .success), (.autoRun, .success): return .ran
        case (.undone, .success): return .undone
        }
    }
}
