import CryptoKit
import Foundation

/// The one derivation of an idempotency key. The model engine and the
/// model-free runtime both call it, so a write staged by either path is
/// recognized by the other when they share a receipt log.
package enum IdempotencyKey {
    /// Keys are exact, not semantic: same intent string, same tool, same
    /// canonical arguments. Arguments are re-serialized with sorted keys so
    /// a tool whose JSON key order varies between processes cannot dodge
    /// idempotency; fields are length-prefixed so no crafted delimiter can
    /// make two different calls collide.
    ///
    /// `scope` separates calls that share tool and arguments: a key the client sent, a nonce
    /// for a repeatable write, the app state a call is pinned to. With `secret` the key is an HMAC, so a reader of the log cannot
    /// confirm a guess of short arguments by hashing it. A log that keeps plain arguments passes
    /// no secret, and then both engines derive the same key.
    package static func derive(
        intent: String, toolName: String, argumentsJSON: String, scope: [String] = [], secret: SymmetricKey? = nil
    ) -> String {
        var material = Data()
        for field in [intent, toolName, canonicalJSON(argumentsJSON)] + scope {
            let bytes = Data(field.utf8)
            material.append(Data("\(bytes.count):".utf8))
            material.append(bytes)
        }
        return ReceiptContent.hex(material, secret: secret)
    }

    package static func canonicalJSON(_ raw: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed]),
              let string = String(data: data, encoding: .utf8) else {
            return raw
        }
        return string
    }
}

package func latencyMS(since start: ContinuousClock.Instant) -> Int {
    let elapsed = start.duration(to: .now).components
    return Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
}
