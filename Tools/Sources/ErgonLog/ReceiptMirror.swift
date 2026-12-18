import CryptoKit
import Foundation

/// A copy of `Receipt` from ErgonCore (Sources/ErgonCore/Receipt.swift). The Tools package cannot
/// import the library, so this mirror keeps the same property names, enum cases and coding
/// strategies. The synthesized Codable then writes the same bytes, which is what makes the hash
/// check below agree with the store's.
///
/// If the receipt format changes, `LogFixtureTests` in the root package fails first. Then update
/// this file and regenerate the fixture with `ERGON_WRITE_LOG_FIXTURE=1 swift test --filter LogFixtureTests`.
struct MirrorReceipt: Codable {
    enum Decision: String, Codable {
        case approved
        case denied
        case autoRead
        case autoRun
        case undone
        case refused
    }

    enum Outcome: Codable, Equatable {
        case pending
        case success(String)
        case failure(String)
        case denied
    }

    /// The store's marker for a request nobody answered in time (`Receipt.expiredReason`).
    static let expiredReason = "ergon:expired"

    let id: UUID
    let timestamp: Date
    let intent: String
    let toolName: String
    let argumentsJSON: String
    let idempotencyKey: String?
    let decision: Decision
    let outcome: Outcome
    let latencyMS: Int
    /// The calling client's own name for itself. Left out of the line when absent.
    let client: String?
    let prevHash: String
    let hash: String

    struct Body: Codable {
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

    var body: Body {
        Body(id: id, timestamp: timestamp, intent: intent, toolName: toolName,
             argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
             decision: decision, outcome: outcome, latencyMS: latencyMS,
             client: client, prevHash: prevHash)
    }

    init(body: Body) {
        id = body.id
        timestamp = body.timestamp
        intent = body.intent
        toolName = body.toolName
        argumentsJSON = body.argumentsJSON
        idempotencyKey = body.idempotencyKey
        decision = body.decision
        outcome = body.outcome
        latencyMS = body.latencyMS
        client = body.client
        prevHash = body.prevHash
        hash = Self.computeHash(of: body)
    }

    static let genesisHash = String(repeating: "0", count: 64)

    /// SHA-256 of the canonical JSON of everything except `hash`.
    static func computeHash(of body: Body) -> String {
        // Encoding a struct of strings, numbers, a UUID and a Date cannot fail.
        let data = try! canonicalEncoder.encode(body)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static let canonicalEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// The sidecar `<log>.head` the store writes after every append.
struct MirrorHead: Codable {
    let count: Int
    let lastHash: String
}
