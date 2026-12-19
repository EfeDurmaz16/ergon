import Foundation
import os
import CryptoKit

/// One line in the append-only execution log. Every consequential execution,
/// denial, refusal, and read-tool call produces a receipt. Receipts form a
/// hash chain: each hash covers the receipt body plus the previous receipt's
/// hash. Edits and deletions that break a link are detected, and a sidecar
/// head anchor exposes trailing truncation. A writer who rewrites the whole
/// file AND its anchor with recomputed hashes can still forge: resisting
/// that needs a key or anchor outside the file system (planned, not in v0.1).
public struct Receipt: Codable, Sendable, Equatable, Identifiable {
    /// Who decided that the call may run, or that it may not.
    public enum Decision: String, Codable, Sendable {
        /// The user approved a write.
        case approved
        /// The user said no, or the approval ended without a yes.
        case denied
        /// A read ran without asking, because it changes nothing.
        case autoRead
        /// A reversible tool ran without asking, because it can be undone.
        case autoRun
        /// The user undid a previously auto-run action.
        case undone
        /// The user approved, but the runtime refused to execute: a prior
        /// execution of the same idempotency key is unresolved or in flight.
        case refused
    }

    /// How the call ended.
    public enum Outcome: Codable, Sendable, Equatable {
        /// Approval was granted and execution is in flight. A `pending`
        /// receipt with no later terminal receipt for the same idempotency
        /// key means the process died mid-execution; Ergon then refuses to
        /// re-execute that key (fail closed).
        case pending
        /// The tool ran; the payload is the tool's own summary of what happened.
        case success(String)
        /// The tool threw; by contract that means it made no external effect.
        case failure(String)
        /// The user rejected the staged call. Nothing executed.
        case denied
    }

    /// The failure text of a request that nobody answered in time. It is a fixed marker, not the
    /// person's data, so it is written as it is in a log that keeps digests too.
    public static let expiredReason = "ergon:expired"

    /// True for a write nobody answered before the approval timed out. It did not run. The
    /// decision is `denied`, so a reader that does not know about expiry shows it as denied;
    /// the outcome tells the two apart: the person did not say no.
    public var isExpired: Bool { decision == .denied && outcome == .failure(Self.expiredReason) }

    public let id: UUID
    /// When the receipt was written.
    public let timestamp: Date
    /// What the call is for, as the host recorded it.
    public let intent: String
    /// The tool that was called.
    public let toolName: String
    /// The arguments as canonical JSON, or what the receipt content setting leaves of them.
    public let argumentsJSON: String
    /// The key that marks two calls as the same write. nil for a read.
    public let idempotencyKey: String?
    /// Who decided that the call may run, or that it may not.
    public let decision: Decision
    /// How the call ended.
    public let outcome: Outcome
    /// How long the call took, in milliseconds.
    public let latencyMS: Int
    /// The name the calling client gave for itself (`clientInfo.name` over MCP), cleaned and
    /// capped. It is the client's own claim, not proof. Absent when the client gave none, for a
    /// call made by the in-app model, and in every receipt written before this field existed;
    /// an absent value is left out of the line, so those receipts keep their hash.
    public let client: String?
    /// On the receipt of an approved write that ran: whether the write left a step the person
    /// can undo from the Edit menu. Absent when it is not known (the tool does not report it, or
    /// an undo group was already open), on every other kind of receipt, and in receipts written
    /// before this field existed; an absent value is left out of the line, so those keep their hash.
    public let undo: Undo?
    /// The Edit menu name of the step when ``undo`` is `registered`, cleaned and capped.
    public let undoName: String?
    /// On an `undone` receipt: the `id` of the receipt of the write that was taken back.
    public let undoOf: UUID?
    /// The id a client gave to every call of one turn (`_meta["dev.ergon/correlationId"]`), so
    /// receipts in several apps' logs can be matched. Not part of `hash`, so a reader that does
    /// not know this field still verifies the chain. It is bound to the line through `id`
    /// instead: see ``Correlation``. Absent when the client sent none.
    public let correlation: Correlation?
    /// The hash of the receipt before this one in the log.
    public let prevHash: String
    /// The hash of this receipt, which covers its fields and `prevHash`. A changed or removed
    /// line breaks the chain from there on.
    public let hash: String

    /// A correlation id and the random seal that, with it, determines the receipt's `id`.
    /// `id` is in the hash chain, so an edit to the correlation alone (changed, added, removed)
    /// breaks the line for a reader that checks ``Receipt/correlationIntact``, while a reader that
    /// does not know the field ignores it and sees a valid chain. There is no key: like the chain,
    /// this detects edits that do not rebuild the chain, not a rewrite of the log and its head.
    /// The id itself is the client's claim, a label like ``client``.
    public struct Correlation: Codable, Sendable, Equatable {
        /// The correlation id the client sent.
        public let id: String
        /// Random hex chosen when the receipt was written; with `id` it determines the receipt's `id`.
        public let seal: String

        /// A version 8 UUID from SHA-256 over a fixed label, the correlation id and the seal.
        package static func receiptID(id: String, seal: String) -> UUID {
            var bytes = Array(SHA256.hash(data: Data("dev.ergon/correlation/v1\n\(id)\n\(seal)".utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0F) | 0x80
            bytes[8] = (bytes[8] & 0x3F) | 0x80
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }

        package static func make(id: String) -> (Correlation, receiptID: UUID) {
            let seal = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            return (Correlation(id: id, seal: seal), receiptID(id: id, seal: seal))
        }
    }

    /// False when the line's correlation does not determine its `id`, or when an `id` made from
    /// a correlation has lost it. Ids without a correlation are random version 4 UUIDs.
    public var correlationIntact: Bool {
        let version = id.uuid.6 >> 4
        guard let correlation else { return version != 8 }
        return id == Correlation.receiptID(id: correlation.id, seal: correlation.seal)
    }

    /// Canonical JSON of everything except `hash`, hashed with SHA-256.
    /// Including `prevHash` in the body is what links the chain.
    package static func computeHash(of body: Body) -> String {
        let data = try! Self.canonicalEncoder.encode(body)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a write left an undo step. See ``Receipt/undo``.
    public enum Undo: String, Codable, Sendable {
        /// The write registered an undo step.
        case registered
        /// The write registered nothing, so it cannot be undone from the Edit menu.
        case nothing
    }

    /// One line of visible text, at most 80 characters, or nil when nothing is left.
    package static func undoName(_ name: String?) -> String? {
        guard let name else { return nil }
        let line = name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && $0.properties.generalCategory != .format
        }
        let text = String(String(String.UnicodeScalarView(line)).prefix(80)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    package struct Body: Codable {
        let id: UUID
        let timestamp: Date
        let intent: String
        let toolName: String
        let argumentsJSON: String
        let idempotencyKey: String?
        let decision: Decision
        let outcome: Outcome
        let latencyMS: Int
        var client: String? = nil
        var undo: Undo? = nil
        var undoName: String? = nil
        var undoOf: UUID? = nil
        let prevHash: String
    }

    package var body: Body {
        Body(id: id, timestamp: timestamp, intent: intent, toolName: toolName,
             argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
             decision: decision, outcome: outcome, latencyMS: latencyMS,
             client: client, undo: undo, undoName: undoName, undoOf: undoOf, prevHash: prevHash)
    }

    package init(body: Body, correlation: Correlation? = nil) {
        self.correlation = correlation
        self.id = body.id
        self.timestamp = body.timestamp
        self.intent = body.intent
        self.toolName = body.toolName
        self.argumentsJSON = body.argumentsJSON
        self.idempotencyKey = body.idempotencyKey
        self.decision = body.decision
        self.outcome = body.outcome
        self.latencyMS = body.latencyMS
        self.client = body.client
        self.undo = body.undo
        self.undoName = body.undoName
        self.undoOf = body.undoOf
        self.prevHash = body.prevHash
        self.hash = Self.computeHash(of: body)
    }

    /// Deterministic encoder: sorted keys, second-precision ISO 8601 dates.
    /// Hash verification re-encodes a decoded receipt, so encoding must be
    /// stable across encode/decode round trips.
    package static let canonicalEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    package static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// How a write tells its receipt whether it left an undo step. The runtime sets ``recorder``
/// around an approved write; whatever runs the write (``ErgonUndoStep`` for a live write) calls
/// ``Recorder/record(_:name:)`` once it knows. A write that says nothing leaves the fields out.
public enum ReceiptUndo {
    /// Collects what the write running in this task left behind.
    public final class Recorder: Sendable {
        private let state = OSAllocatedUnfairLock<(undo: Receipt.Undo, name: String?)?>(initialState: nil)
        private let sealed = OSAllocatedUnfairLock<UUID?>(initialState: nil)
        /// An empty recorder: nothing recorded yet.
        public init() {}
        /// The id of the write's receipt, once the write has ended well and its receipt is
        /// written. Nil before that, and for a write that failed. An app keeps what it needs
        /// to undo a write with the recorder the write reported to, and finds it by this id.
        public var receiptID: UUID? { sealed.withLock { $0 } }
        package func seal(_ id: UUID) { sealed.withLock { $0 = id } }
        /// What was recorded, or nil when nothing was.
        public var value: (undo: Receipt.Undo, name: String?)? { state.withLock { $0 } }
        /// `name` is the Edit menu name of the step, kept only with `registered`.
        public func record(_ undo: Receipt.Undo, name: String? = nil) {
            state.withLock { $0 = (undo, undo == .registered ? name : nil) }
        }
    }

    /// Set by the runtime around one approved write.
    @TaskLocal public static var recorder: Recorder?
}

/// The client the current task is serving, written into every receipt appended from it.
package enum ReceiptClient {
    @TaskLocal package static var name: String?
}

/// The correlation id of the call the current task is serving, written into every receipt
/// appended from it.
package enum ReceiptCorrelation {
    @TaskLocal package static var id: String?

    /// 1 to 128 visible ASCII characters, like an idempotency key.
    package static func isValid(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}
