import Foundation
import ErgonMCP // ergon:entry
MCPServer.serveIfRequested(name: "NotesDemo", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes) // ergon:entry

public struct NoteStore {
    public init() {}
    /// Count notes whose title contains the query.
    public func countNotes(matching query: String) -> Int {
        ["Swift tips", "Groceries", "Swift concurrency"].filter { $0.contains(query) }.count
    }
}

print("Notes Demo UI would start here")
