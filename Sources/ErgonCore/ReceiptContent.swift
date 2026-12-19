import CryptoKit
import Foundation

/// What a receipt keeps of an action's arguments and result.
public enum ReceiptContent: Sendable, Equatable {
    /// Arguments and results in plain text. Useful while developing.
    case full
    /// Keyed digests only: HMAC-SHA256 under a random key kept in a 0600 file next to the log
    /// (`<log>.key`). The chain, decisions, timing and duplicate detection still work, and the
    /// log holds no argument or result text. A reader of the log alone cannot test a guess of a
    /// short value. A reader who also has the key file can, so keep both private.
    case digests

    package func arguments(_ json: String, secret: SymmetricKey?) -> String {
        switch self {
        case .full: json
        case .digests: JSONValue.object([Self.label(secret): .string(Self.hex(Data(json.utf8), secret: secret))]).jsonString
        }
    }

    package func outcome(_ outcome: Receipt.Outcome, secret: SymmetricKey?) -> Receipt.Outcome {
        guard self == .digests else { return outcome }
        func seal(_ text: String) -> String { Self.label(secret) + ":" + Self.hex(Data(text.utf8), secret: secret) }
        switch outcome {
        case .success(let text): return .success(seal(text))
        case .failure(let text): return .failure(seal(text))
        case .pending, .denied: return outcome
        }
    }

    static func label(_ secret: SymmetricKey?) -> String { secret == nil ? "sha256" : "hmac-sha256" }

    /// Lowercase hex of HMAC-SHA256 under `secret`, or of plain SHA-256 without one.
    static func hex(_ data: Data, secret: SymmetricKey?) -> String {
        let bytes: [UInt8]
        if let secret {
            bytes = Array(HMAC<SHA256>.authenticationCode(for: data, using: secret))
        } else {
            bytes = Array(SHA256.hash(data: data))
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
