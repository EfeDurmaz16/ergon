import CryptoKit
import Foundation
#if canImport(CoreData)
import CoreData
#endif
#if canImport(SwiftData)
import SwiftData
#endif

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
        /// Where the range starts, in UTF-16 units, or the first row.
        public var location: Int
        /// How many units or rows it covers.
        public var length: Int

        /// A range from its start and length.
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
    /// The selected ranges, in order: text ranges, or rows of a table. Empty when the context has
    /// no such selection.
    public var selection: [Selection]
    /// The ids of the selected items, for a selection that is a set of things and not a range,
    /// such as the notes selected in a list. Sorted, so the order of a set does not matter.
    public var items: [String]

    /// A token from its parts. `items` are sorted, so the order you pass them in does not matter.
    public init(
        object: String, document: String, window: String? = nil, version: String, selection: [Selection] = [],
        items: [String] = []
    ) {
        self.object = object
        self.document = document
        self.window = window
        self.version = version
        self.selection = selection
        self.items = items.sorted()
    }

    /// The context of a write that only has to land on the same object: `object` itself, with no
    /// version and no selection. Nil when there is no object. See ``DynamicTool/pinnedToReceiver(_:)``.
    public static func receiver(_ object: Any?) -> ErgonContextToken? {
        guard let object else { return nil }
        // A value has no identity to compare: every copy is "the same one". Only its presence counts.
        guard type(of: object) is AnyClass else {
            let name = String(reflecting: type(of: object))
            return ErgonContextToken(object: name, document: name, window: nil, version: "", selection: [])
        }
        let identity = ErgonObjectIdentity.of(object as AnyObject)
        // Another document, view or model in front is "another document". Another stored record
        // is not: the user selected another row of the same window.
        return ErgonContextToken(object: identity, document: isStoredRecord(object) ? "" : identity, window: nil, version: "", selection: [])
    }

    /// The token of a model object that keeps its own selection, for ``ErgonContextProviding``.
    ///
    /// `selected` holds the ids of the selected items. `content` is anything that changes when
    /// the data the action touches changes: the items themselves, or a change counter.
    ///
    ///     extension Library: ErgonContextProviding {
    ///         func contextToken() -> ErgonContextToken? {
    ///             .selection(in: self, selected: selection.map(\.uuidString), content: notes)
    ///         }
    ///     }
    public static func selection<Content: Hashable>(
        in object: AnyObject, selected: some Sequence<String>, content: Content
    ) -> ErgonContextToken {
        let identity = ErgonObjectIdentity.of(object)
        // Hasher is seeded per process, which is as long as a token lives.
        var hasher = Hasher()
        hasher.combine(content)
        return ErgonContextToken(
            object: identity, document: identity, version: String(hasher.finalize()), items: Array(selected))
    }

    /// A content version for text: the SHA-256 of its UTF-8 bytes.
    public static func version(ofText text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// One string for the whole token. Equal tokens have equal digests.
    public var digest: String {
        var material = Data()
        let ranges = selection.map { "\($0.location)+\($0.length)" }.joined(separator: ",")
        // Each id is length-prefixed too, so ["a,b"] and ["a", "b"] differ.
        let ids = items.map { "\($0.utf8.count):\($0)" }.joined()
        for field in [object, document, window ?? "", version, ranges, ids] {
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
    /// The context as it is now, or nil when the object has none, such as after its window closed.
    @MainActor func contextToken() -> ErgonContextToken?
}

/// A name for one object that no other object gets in this launch.
///
/// An address is not one: after a document closes, the next one opened is often allocated where
/// the old one was. A write on the new document would then look like a repeat of the same write
/// on the old one and be refused as a duplicate, and a pin could match an object that is gone.
enum ErgonObjectIdentity {
    private nonisolated(unsafe) static var key: UInt8 = 0
    private nonisolated(unsafe) static var last: UInt64 = 0
    private static let lock = NSLock()

    static func of(_ object: AnyObject) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let known = objc_getAssociatedObject(object, &key) as? NSNumber { return String(known.uint64Value, radix: 16) }
        last += 1
        // The number lives and dies with the object.
        objc_setAssociatedObject(object, &key, NSNumber(value: last), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return String(last, radix: 16)
    }
}

/// A SwiftData model or a Core Data object.
private func isStoredRecord(_ object: Any) -> Bool {
    #if canImport(CoreData)
    if object is NSManagedObject { return true }
    #endif
    #if canImport(SwiftData)
    if #available(macOS 14, iOS 17, *), object is any PersistentModel { return true }
    #endif
    return false
}

/// The context a write was approved for is not the current one. Nothing was written.
public struct ErgonContextChanged: ToolRefusal, Equatable, CustomStringConvertible {
    /// What differs between the context a write was approved for and the current one.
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
        /// What the client read before the call is not what is there now.
        case read
        /// It would run on another object, such as another selected record.
        case object
    }

    /// The code a client can match on.
    public static let code = "context_changed"

    /// What differs.
    public let cause: Cause
    /// The code a client gets: `context_changed`.
    public var code: String { Self.code }

    /// A refusal for this cause.
    public init(_ cause: Cause) {
        self.cause = cause
    }

    /// Why `current` is not the context `pinned` describes, or nil when it is.
    public static func between(_ pinned: ErgonContextToken, and current: ErgonContextToken?) -> ErgonContextChanged? {
        guard let current else { return ErgonContextChanged(.closed) }
        if current.document != pinned.document { return ErgonContextChanged(.document) }
        if current.object != pinned.object { return ErgonContextChanged(.object) }
        if current.window != pinned.window { return ErgonContextChanged(.window) }
        if current.version != pinned.version { return ErgonContextChanged(.content) }
        if current.selection != pinned.selection || current.items != pinned.items { return ErgonContextChanged(.selection) }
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
            case .read: "The document, its content or the selection is not what was read."
            case .object: "It would now run on something else than what it was approved for."
            }
        return "\(what) Nothing was written. Read the current state and ask again."
    }

    /// The code, then the sentence.
    public var description: String { "\(Self.code): \(reason)" }
}
