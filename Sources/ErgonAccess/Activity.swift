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
        /// Nobody answered before the approval timed out. It did not run.
        case expired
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

/// What one AI app did, by the name it gave for itself. Calls with no name are one group.
struct ClientHistory: Identifiable, Equatable, Sendable {
    /// How many of the newest items are kept per AI app.
    static let itemLimit = 20

    var client: String?
    /// Newest first, at most ``itemLimit``.
    var items: [ActivityItem]
    var reads = 0
    /// Writes the user approved and that ran.
    var changes = 0
    var denied = 0
    /// Asked for and not run, failed, or interrupted.
    var other = 0
    var last: Date
    var id: String { client ?? "" }

    /// "3 reads, 1 change, 1 denied", in the order a person asks about them.
    var summary: String {
        [
            reads == 0 ? nil : reads == 1 ? L("%lld read", reads) : L("%lld reads", reads),
            changes == 0 ? nil : changes == 1 ? L("%lld change", changes) : L("%lld changes", changes),
            denied == 0 ? nil : L("%lld denied", denied),
            other == 0 ? nil : L("%lld not completed", other),
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

/// What the receipt logs gave, and what could not be shown.
struct ActivityRead: Equatable, Sendable {
    /// Newest first.
    var items: [ActivityItem] = []
    /// Logs that exist and could not be opened.
    var unreadableLogs = 0
    /// Lines that are not a receipt this version understands.
    var skippedLines = 0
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
        Array(read(in: directory).items.prefix(limit))
    }

    /// Everything the end of each receipt log in `directory` holds, newest first, with a count of
    /// what could not be read. A folder that does not exist yet is simply empty.
    static func read(in directory: URL) -> ActivityRead {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var result = ActivityRead()
        // Receipts carry whole seconds. Position in the log breaks ties, so a burst stays in order.
        var items: [(item: ActivityItem, file: String, position: Int)] = []
        for name in names where name.hasPrefix("receipts") && name.hasSuffix(".jsonl") {
            guard let tail = tail(of: directory.appending(path: name)) else {
                result.unreadableLogs += 1
                continue
            }
            result.skippedLines += tail.skipped
            items += summarize(tail.receipts).enumerated().map { ($0.element, name, $0.offset) }
        }
        items.sort { ($0.item.time, $0.file, $0.position) > ($1.item.time, $1.file, $1.position) }
        result.items = items.map(\.item)
        return result
    }

    /// The receipts at the end of one log and how many of its lines did not decode, or nil when
    /// the log cannot be opened.
    static func tail(of url: URL) -> (receipts: [Receipt], skipped: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        // A tail that starts mid-file starts mid-line.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        let receipts = lines.compactMap { try? Receipt.decoder.decode(Receipt.self, from: Data($0)) }
        return (receipts, lines.count - receipts.count)
    }

    /// `items`, newest first, grouped by the name each AI app gave. The app heard from last is first.
    static func histories(_ items: [ActivityItem]) -> [ClientHistory] {
        var order: [String] = []
        var groups: [String: ClientHistory] = [:]
        for item in items {
            let key = item.client ?? ""
            if groups[key] == nil {
                order.append(key)
                groups[key] = ClientHistory(client: item.client, items: [], last: item.time)
            }
            switch item.result {
            case .read: groups[key]?.reads += 1
            case .approved: groups[key]?.changes += 1
            case .denied: groups[key]?.denied += 1
            case .notRun, .failed, .interrupted, .expired: groups[key]?.other += 1
            }
            if (groups[key]?.items.count ?? 0) < ClientHistory.itemLimit { groups[key]?.items.append(item) }
        }
        return order.compactMap { groups[$0] }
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
            // Before the failure case: an expired request is a denial with a failure outcome.
            case _ where receipt.isExpired: result = .expired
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
