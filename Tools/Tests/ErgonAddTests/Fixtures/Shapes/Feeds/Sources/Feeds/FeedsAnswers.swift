import Foundation

/// What an AI client may ask Feeds, bound with `ergon add`. Each call goes through `Library.shared`,
/// the object the windows of the running app read from.
@MainActor enum FeedsAnswers {
    struct EntryLine: Codable {
        var entryID: String
        var accountID: String
        var title: String
        var feed: String
    }

    struct NotFound: LocalizedError {
        var errorDescription: String?
    }

    /// The newest unread articles across all accounts, newest first.
    static func unreadEntries(limit: Int) async -> [EntryLine] {
        var lines: [(Date, EntryLine)] = []
        for account in Library.shared.accounts {
            for id in await account.fetchUnread(limit: max(1, min(limit, 200))) {
                guard let entry = account.entry(withID: id) else { continue }
                let feed = account.subscription(withID: entry.feedID)?.name ?? ""
                lines.append((entry.published, EntryLine(entryID: entry.entryID, accountID: entry.accountID, title: entry.title, feed: feed)))
            }
        }
        return lines.sorted { $0.0 > $1.0 }.prefix(max(1, limit)).map(\.1)
    }

    /// Marks one article as read. Pass the entryID and accountID that unreadEntries returned.
    static func markAsRead(entryID: String, accountID: String) async throws -> String {
        guard let account = Library.shared.existingAccount(accountID: accountID), account.entry(withID: entryID) != nil else {
            throw NotFound(errorDescription: "Feeds has no such article. Read the unread articles again.")
        }
        try await account.mark(entryIDs: [entryID], read: true)
        return "Marked as read."
    }

    /// Subscribes to a feed in the default account. Feeds looks the address up first and refuses one that is not a feed.
    static func addFeed(address: String) async throws -> String {
        let account = Library.shared.defaultAccount
        let subscription: Subscription = try await withCheckedThrowingContinuation { continuation in
            account.subscribe(address: address) { continuation.resume(with: $0) }
        }
        return "Added \(subscription.name)."
    }
}
