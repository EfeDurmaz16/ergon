import Foundation
import CryptoKit

/// One line in the append-only execution log. Every consequential execution,
/// denial, refusal, and read-tool call produces a receipt. Receipts form a
/// hash chain: each hash covers the receipt body plus the previous receipt's
/// hash. Edits and deletions that break a link are detected, and a sidecar
/// head anchor exposes trailing truncation. A writer who rewrites the whole
/// file AND its anchor with recomputed hashes can still forge: resisting
/// that needs a key or anchor outside the file system (planned, not in v0.1).
public struct Receipt: Codable, Sendable, Equatable, Identifiable {
    public enum Decision: String, Codable, Sendable {
        case approved
        case denied
        case autoRead
        /// A reversible tool ran without asking, because it can be undone.
        case autoRun
        /// The user undid a previously auto-run action.
        case undone
        /// The user approved, but the runtime refused to execute: a prior
        /// execution of the same idempotency key is unresolved or in flight.
        case refused
    }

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
    public let timestamp: Date
    public let intent: String
    public let toolName: String
    public let argumentsJSON: String
    public let idempotencyKey: String?
    public let decision: Decision
    public let outcome: Outcome
    public let latencyMS: Int
    /// The name the calling client gave for itself (`clientInfo.name` over MCP), cleaned and
    /// capped. It is the client's own claim, not proof. Absent when the client gave none, for a
    /// call made by the in-app model, and in every receipt written before this field existed;
    /// an absent value is left out of the line, so those receipts keep their hash.
    public let client: String?
    public let prevHash: String
    public let hash: String

    /// Canonical JSON of everything except `hash`, hashed with SHA-256.
    /// Including `prevHash` in the body is what links the chain.
    package static func computeHash(of body: Body) -> String {
        let data = try! Self.canonicalEncoder.encode(body)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
        let prevHash: String
    }

    package var body: Body {
        Body(id: id, timestamp: timestamp, intent: intent, toolName: toolName,
             argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
             decision: decision, outcome: outcome, latencyMS: latencyMS,
             client: client, prevHash: prevHash)
    }

    package init(body: Body) {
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

/// The client the current task is serving, written into every receipt appended from it.
package enum ReceiptClient {
    @TaskLocal package static var name: String?
}
