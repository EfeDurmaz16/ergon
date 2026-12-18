import ErgonCore
import Foundation

/// One line of what an AI client did, in the user's words. It never carries arguments or results.
struct ActivityItem: Identifiable, Equatable, Sendable {
    enum Result: String, Sendable {
        /// A read ran.
        case read
        /// The user approved a write and it ran.
        case approved
        /// The user said no.
        case denied
        /// It was asked for and did not run: a repeat, or the app refused the input.
        case notRun
        /// It ran and reported an error.
        case failed
        /// It was approved and the app quit before it finished.
        case interrupted
    }

    var id: UUID
    var time: Date
    var tool: String
    var isWrite: Bool
    var result: Result
    /// The name the AI app gave for itself, when it gave one. Its own claim, not proof.
    var client: String?
}

enum ActivityLog {
    /// How much of each log's end is read. Enough for hundreds of receipts, and it keeps a
    /// refresh cheap when the log has grown for months.
    static let tailBytes = 256 * 1024

    /// The newest `limit` items from every receipt log in `directory`, newest first.
    ///
    /// This is a display, not an audit: lines that do not decode are skipped and the hash chain
    /// is not checked here. `ergon log` checks it.
    static func recent(in directory: URL, limit: Int) -> [ActivityItem] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // Receipts carry whole seconds. Position in the log breaks ties, so a burst stays in order.
        var items: [(item: ActivityItem, file: String, position: Int)] = []
        for name in names where name.hasPrefix("receipts") && name.hasSuffix(".jsonl") {
            let summary = summarize(tail(of: directory.appending(path: name)))
            items += summary.enumerated().map { ($0.element, name, $0.offset) }
        }
        items.sort { ($0.item.time, $0.file, $0.position) > ($1.item.time, $1.file, $1.position) }
        return items.prefix(limit).map(\.item)
    }

    static func tail(of url: URL) -> [Receipt] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        // A tail that starts mid-file starts mid-line.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines.compactMap { try? Receipt.decoder.decode(Receipt.self, from: Data($0)) }
    }

    /// Receipts of one log, oldest first, as items. The marker a write leaves before it runs is
    /// folded into its outcome, and shown as interrupted only when no outcome followed.
    static func summarize(_ receipts: [Receipt]) -> [ActivityItem] {
        var finished = Set<String>()
        for receipt in receipts where receipt.decision == .approved || receipt.decision == .autoRun {
            if receipt.outcome != .pending, let key = receipt.idempotencyKey { finished.insert(key) }
        }
        return receipts.compactMap { receipt in
            let result: ActivityItem.Result
            switch (receipt.decision, receipt.outcome) {
            case (.approved, .pending), (.autoRun, .pending):
                if let key = receipt.idempotencyKey, finished.contains(key) { return nil }
                result = .interrupted
            case (.autoRead, .success): result = .read
            case (_, .failure) where receipt.decision != .refused: result = .failed
            case (.approved, _), (.autoRun, _), (.undone, _): result = .approved
            case (.denied, _): result = .denied
            case (.refused, _): result = .notRun
            case (.autoRead, _): result = .failed
            }
            return ActivityItem(
                id: receipt.id, time: receipt.timestamp, tool: receipt.toolName,
                isWrite: receipt.decision != .autoRead, result: result, client: receipt.client)
        }
    }
}
