import Foundation
import os

/// One page of a collection result, so a read cannot flood a client.
///
/// A generated binding for a read that returns an array takes two optional inputs, `limit` and
/// `offset`, and passes the app's whole array through ``ResultPage/page(_:limit:offset:)``. The
/// array the client gets is the page. How much was left out goes to the server through
/// ``ResultPage/recorder``, which adds a plain note and `_meta["dev.ergon/page"]` to the result.
public enum ResultPage {
    /// Items returned when the client does not say.
    public static let defaultLimit = 50
    /// The most items one call returns, whatever the client asks for.
    public static let maxLimit = 200

    /// What one call returned out of the whole collection.
    public struct Info: Sendable, Equatable {
        /// How many items the whole collection has.
        public let total: Int
        /// The position of the first item returned.
        public let offset: Int
        /// How many items this call returned.
        public let returned: Int

        /// Where the next page starts, nil when this page reached the end.
        public var nextOffset: Int? { offset + returned < total ? offset + returned : nil }

        /// A sentence for the client when items were left out, nil when the result is complete.
        public var note: String? {
            if returned == total { return nil }
            if returned == 0 { return "No items at offset \(offset): there are \(total) in all." }
            let range = "items \(offset + 1) to \(offset + returned) of \(total)"
            guard let nextOffset else { return "Showing \(range), the last page." }
            return "Truncated: showing \(range), \(total - nextOffset) more. Call again with offset \(nextOffset) for the next page."
        }
    }

    /// Collects the ``Info`` of the call running in this task.
    package final class Recorder: Sendable {
        private let state = OSAllocatedUnfairLock<Info?>(initialState: nil)
        /// An empty recorder.
        public init() {}
        /// What the call recorded, or nil when it returned no page.
        public var info: Info? { state.withLock { $0 } }
        fileprivate func record(_ info: Info) { state.withLock { $0 = info } }
    }

    /// Set by the server around one call. A tool run without it still pages, and says nothing.
    @TaskLocal package static var recorder: Recorder?

    /// The items from `offset`, at most `limit` of them. `limit` defaults to ``defaultLimit``
    /// and is never more than ``maxLimit``; a negative `offset` counts as 0.
    public static func page<Item>(_ items: [Item], limit: Int?, offset: Int?) -> [Item] {
        let start = min(max(offset ?? 0, 0), items.count)
        let count = min(max(limit ?? defaultLimit, 0), maxLimit, items.count - start)
        // The offset the client asked for, so a page past the end is named as such.
        recorder?.record(Info(total: items.count, offset: max(offset ?? 0, 0), returned: count))
        return Array(items[start..<(start + count)])
    }
}
