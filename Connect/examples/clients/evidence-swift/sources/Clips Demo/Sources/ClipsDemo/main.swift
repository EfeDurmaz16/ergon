import Foundation
import ErgonMCP // ergon:entry
MCPServer.serveIfRequested(name: "ClipsDemo", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes) // ergon:entry

public struct ClipHistory {
    public init() {}
    /// Return the newest clip that contains the text.
    public func latestClip(containing text: String) -> String {
        ["hello world", "swift build", "swift test"].last { $0.contains(text) } ?? ""
    }
}

print("Clips Demo UI would start here")
