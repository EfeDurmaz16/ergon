import CryptoKit
import Foundation

/// What a write was approved against: which object, which document and window, which version of
/// the content, and which selection.
///
/// A write pinned with ``DynamicTool/pinned(to:)`` takes one token when it is staged, before the
/// user is asked, and another right before it runs. If the two differ, nothing is written and the
/// client gets `context_changed`.
///
/// The fields are opaque strings so any app can fill them. Two tokens are the same context only
/// when every field is equal.
public struct ErgonContextToken: Sendable, Equatable, Hashable, Codable {
    /// A UTF-16 range, like `NSRange`.
    public struct Selection: Sendable, Equatable, Hashable, Codable {
        public var location: Int
        public var length: Int

        public init(location: Int, length: Int) {
            self.location = location
            self.length = length
        }
    }

    /// The object the action runs on, such as one text view. Stable while that object lives.
    public var object: String
    /// The document the object shows.
    public var document: String
    /// The window the object is in, if it is in one.
    public var window: String?
    /// The content version: a digest of the text or a change counter. It must change on every edit.
    public var version: String
    /// The selected ranges, in order. Empty when the context has no selection.
    public var selection: [Selection]

    public init(object: String, document: String, window: String? = nil, version: String, selection: [Selection] = []) {
        self.object = object
        self.document = document
        self.window = window
        self.version = version
        self.selection = selection
    }

    /// A content version for text: the SHA-256 of its UTF-8 bytes.
    public static func version(ofText text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// One string for the whole token. Equal tokens have equal digests.
    public var digest: String {
        var material = Data()
        let ranges = selection.map { "\($0.location)+\($0.length)" }.joined(separator: ",")
        for field in [object, document, window ?? "", version, ranges] {
            let bytes = Data(field.utf8)
            material.append(Data("\(bytes.count):".utf8))
            material.append(bytes)
        }
        return SHA256.hash(data: material).map { String(format: "%02x", $0) }.joined()
    }
}

/// An object that knows its own context, for types Ergon cannot read a selection from. A custom
/// canvas or table conforms and returns the document, a version that changes on every edit, and
/// the selection.
public protocol ErgonContextProviding {
    @MainActor func contextToken() -> ErgonContextToken?
}

/// The context a write was approved for is not the current one. Nothing was written.
public struct ErgonContextChanged: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Cause: String, Sendable, Equatable {
        /// The object is gone: its document or window was closed.
        case closed
        /// Another document is in front.
        case document
        /// Another window is in front.
        case window
        /// The content was edited.
        case content
        /// The selection moved.
        case selection
    }

    /// The code a client can match on.
    public static let code = "context_changed"

    public let cause: Cause
    public var code: String { Self.code }

    public init(_ cause: Cause) {
        self.cause = cause
    }

    /// Why `current` is not the context `pinned` describes, or nil when it is.
    public static func between(_ pinned: ErgonContextToken, and current: ErgonContextToken?) -> ErgonContextChanged? {
        guard let current else { return ErgonContextChanged(.closed) }
        if current.document != pinned.document || current.object != pinned.object { return ErgonContextChanged(.document) }
        if current.window != pinned.window { return ErgonContextChanged(.window) }
        if current.version != pinned.version { return ErgonContextChanged(.content) }
        if current.selection != pinned.selection { return ErgonContextChanged(.selection) }
        return nil
    }

    /// One sentence for the client.
    public var reason: String {
        let what =
            switch cause {
            case .closed: "The document or window it was approved for is closed."
            case .document: "Another document is in front than the one it was approved for."
            case .window: "Another window is in front than the one it was approved for."
            case .content: "The content was edited after the request was shown."
            case .selection: "The selection changed after the request was shown."
            }
        return "\(what) Nothing was written. Read the current state and ask again."
    }

    /// The code, then the sentence.
    public var description: String { "\(Self.code): \(reason)" }
}
