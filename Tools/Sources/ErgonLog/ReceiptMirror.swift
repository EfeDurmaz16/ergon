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
    /// Whether an approved write left an undo step ("registered" or "nothing"), its Edit menu
    /// name, and on an `undone` line the id of the write taken back. Left out when absent.
    let undo: String?
    let undoName: String?
    let undoOf: UUID?
    /// The client's id for one turn, with the seal that ties it to `id`. Not part of `hash`.
    let correlation: Correlation?
    let prevHash: String
    let hash: String

    struct Correlation: Codable, Equatable {
        let id: String
        let seal: String

        /// Same derivation as `Receipt.Correlation.receiptID` in ErgonCore.
        static func receiptID(id: String, seal: String) -> UUID {
            var bytes = Array(SHA256.hash(data: Data("dev.ergon/correlation/v1\n\(id)\n\(seal)".utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0F) | 0x80
            bytes[8] = (bytes[8] & 0x3F) | 0x80
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }
    }

    /// Same rule as `Receipt.correlationIntact`: the correlation determines `id`, and an id
    /// made from one (version 8) never comes without it.
    var correlationIntact: Bool {
        guard let correlation else { return id.uuid.6 >> 4 != 8 }
        return id == Correlation.receiptID(id: correlation.id, seal: correlation.seal)
    }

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
        var undo: String? = nil
        var undoName: String? = nil
        var undoOf: UUID? = nil
        let prevHash: String
    }

    var body: Body {
        Body(id: id, timestamp: timestamp, intent: intent, toolName: toolName,
             argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
             decision: decision, outcome: outcome, latencyMS: latencyMS,
             client: client, undo: undo, undoName: undoName, undoOf: undoOf, prevHash: prevHash)
    }

    init(body: Body, correlation: Correlation? = nil) {
        self.correlation = correlation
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
        undo = body.undo
        undoName = body.undoName
        undoOf = body.undoOf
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
