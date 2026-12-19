import Foundation

/// What an AI client may ask Feeds. Each function is bound with `ergon add` and reaches an
/// object the app already keeps, so it answers from the running app.
enum FeedsAnswers {
    /// The app has not finished starting.
    // Hand edit: LocalizedError instead of CustomStringConvertible, so the sentence reaches the client, and the
    // sentence itself: the guard below fails on an account id Feeds does not have.
    struct NotReady: LocalizedError {
        var errorDescription: String? { "Feeds has no such account. Read the unread articles again." }
    }

    /// A name the app does not have.
    struct UnknownName: Error, CustomStringConvertible {
        var name: String
        var description: String { "Feeds has nothing named \(name)." }
    }

    // Hand edit: the result. `ergon facade` returned the bare ids, as fetchUnread does.
    struct EntryLine: Codable {
        var entryID: String
        var title: String
        var feed: String
    }

    /// The newest unread articles of one account, newest first. The account on this Mac is "onMyMac".
    @MainActor static func unreadEntries(accountID: String, limit: Int) async throws -> [EntryLine] {
        guard let source = Library.shared.existingAccount(accountID: accountID) else { throw NotReady() }
        let found = await source.fetchUnread(limit: limit)
        // Hand edit: from here to the end of the function.
        return found.compactMap { source.entry(withID: $0) }.sorted { $0.published > $1.published }.map {
            EntryLine(entryID: $0.entryID, title: $0.title, feed: source.subscription(withID: $0.feedID)?.name ?? "")
        }
    }

    /// Marks articles as read or unread. Pass entryIDs that unreadEntries returned. Call unreadEntries afterwards to check.
    // Hand edit: `entryIDs` is an array. `ergon facade` copied Set<String> from mark, `ergon add` accepted it,
    // and the generated call did not compile.
    @MainActor static func markAsRead(accountID: String, entryIDs: [String], read: Bool) async throws -> String {
        guard let source = Library.shared.existingAccount(accountID: accountID) else { throw NotReady() }
        try await source.mark(entryIDs: Set(entryIDs), read: read)
        return read ? "Marked as read." : "Marked as unread."  // Hand edit: this line and the String result.
    }

    /// Subscribes to a feed. Feeds looks the address up first and refuses one that is not a feed.
    @MainActor static func addFeed(accountID: String, address: String) async throws -> String {
        guard let source = Library.shared.existingAccount(accountID: accountID) else { throw NotReady() }
        // Hand edit: the result. Subscription is not Encodable, so the function returns a sentence.
        let subscription: Subscription = try await withCheckedThrowingContinuation { continuation in
            source.subscribe(address: address, completion: { continuation.resume(with: $0) })
        }
        return "Added \(subscription.name)."
    }
}
