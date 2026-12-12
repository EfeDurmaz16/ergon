import ErgonMCP
import ErgonPlaygroundKit
import Foundation

let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-mcp-\(UUID())")
defer { try? FileManager.default.removeItem(at: directory) }

let server = try MCPServer(
    toolsets: PlaygroundWorkspace().readOnlyToolsets,
    exposing: ["getNextMeeting"], receiptsURL: directory.appending(path: "reads.jsonl"))
while let line = readLine() {
    if let response = await server.handle(line) {
        try FileHandle.standardOutput.write(contentsOf: Data((response + "\n").utf8))
    }
}
