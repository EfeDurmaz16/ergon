import Foundation

/// What the running app has noted since it started. It lives in memory only, so another process
/// that asks starts with an empty list of its own.
@MainActor var deskSessionNotes: [String] = []

/// A facade over state the app holds in a global, the way many apps keep their long-lived objects.
enum DeskStatus {
    /// The notes the running app has collected since it started.
    @MainActor static func sessionNotes() -> [String] {
        deskSessionNotes
    }

    /// The file types Desk opens. The same answer in any process.
    static func fileTypes() -> [String] {
        ["paper", "memo"]
    }
}
