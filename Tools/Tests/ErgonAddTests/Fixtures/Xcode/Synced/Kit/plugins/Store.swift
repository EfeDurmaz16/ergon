/// Settings kept in memory.
public final class Store: @unchecked Sendable {
    public static let shared = Store()
    private var values: [String: String] = [:]

    /// Whether a value is stored under the key.
    public func exist(key: String) -> Bool { values[key] != nil }
}
