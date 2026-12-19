import Foundation

/// One article of a subscription.
struct Entry: Sendable {
    let entryID: String
    let accountID: String
    let feedID: String
    let title: String
    let published: Date
    var isRead = false
}

struct Subscription: Sendable {
    let feedID: String
    let name: String
    let address: String
}

struct SubscribeError: LocalizedError {
    var errorDescription: String?
}

/// A place subscriptions live in: on this Mac, or with a sync service.
@MainActor final class Account {
    let accountID: String
    private(set) var subscriptions: [Subscription] = []
    private var entries: [String: Entry] = [:]

    init(accountID: String) { self.accountID = accountID }

    func insert(_ entry: Entry) { entries[entry.entryID] = entry }

    func restore(_ subscription: Subscription) { subscriptions.append(subscription) }

    func fetchUnread(limit: Int) async -> Set<String> {
        Set(entries.values.filter { !$0.isRead }.sorted { $0.published > $1.published }.prefix(limit).map(\.entryID))
    }

    func entry(withID entryID: String) -> Entry? { entries[entryID] }

    func subscription(withID feedID: String) -> Subscription? { subscriptions.first { $0.feedID == feedID } }

    func mark(entryIDs: Set<String>, read: Bool) async throws {
        for id in entryIDs where entries[id] != nil { entries[id]!.isRead = read }
    }

    /// Looks the address up first, as a real reader downloads the feed. Answers later, on the main queue.
    func subscribe(address: String, completion: @escaping @MainActor (Result<Subscription, Error>) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                guard let host = URL(string: address)?.host, address.hasSuffix(".xml") else {
                    return completion(.failure(SubscribeError(errorDescription: "\(address) is not a feed.")))
                }
                let subscription = Subscription(feedID: address, name: host, address: address)
                self.subscriptions.append(subscription)
                completion(.success(subscription))
            }
        }
    }
}

/// Every account of the running app. The windows read from this one object.
@MainActor final class Library {
    static var shared = Library()

    let defaultAccount = Account(accountID: "onMyMac")
    private(set) var accounts: [Account]

    private init() { accounts = [defaultAccount] }

    func existingAccount(accountID: String) -> Account? { accounts.first { $0.accountID == accountID } }

    /// What a launch loads from disk. The fixture has no disk, so the launch arguments say how many.
    func load(unread count: Int) {
        defaultAccount.restore(Subscription(feedID: "https://example.com/news.xml", name: "Example News", address: "https://example.com/news.xml"))
        for number in 1...max(count, 1) {
            defaultAccount.insert(Entry(
                entryID: "entry-\(number)", accountID: "onMyMac", feedID: "https://example.com/news.xml",
                title: "Story \(number)", published: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + number))))
        }
    }
}
