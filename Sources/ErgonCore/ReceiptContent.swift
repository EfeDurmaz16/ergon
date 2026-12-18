import CryptoKit
import Foundation

/// What a receipt keeps of an action's arguments and result.
public enum ReceiptContent: Sendable, Equatable {
    /// Arguments and results in plain text. Useful while developing.
    case full
    /// SHA-256 digests only. The chain, decisions, timing and idempotency still work,
    /// but the log never holds the user's data.
    case digests

    package func arguments(_ json: String) -> String {
        switch self {
        case .full: json
        case .digests: JSONValue.object(["sha256": .string(Self.digest(json))]).jsonString
        }
    }

    package func outcome(_ outcome: Receipt.Outcome) -> Receipt.Outcome {
        guard self == .digests else { return outcome }
        switch outcome {
        case .success(let text): return .success("sha256:" + Self.digest(text))
        case .failure(let text): return .failure("sha256:" + Self.digest(text))
        case .pending, .denied: return outcome
        }
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
