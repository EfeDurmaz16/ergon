import Ergon
import ErgonMCP
import Foundation

/// Example-local stand-in for the planned `ErgonMCP.serveIfRequested`. Delete once core ships it.
/// Returns immediately unless argv[1] is `mcp`. Otherwise serves stdio MCP and never returns.
/// No AppKit launch, no app delegate, logs on stderr only.
public enum ErgonEntry {
    @MainActor
    public static func serveIfRequested(
        name: String, reads: Set<String>, actions: @escaping @MainActor () async throws -> [DynamicTool]
    ) {
        guard CommandLine.arguments.dropFirst().first == "mcp" else { return }
        Task { @MainActor in
            let directory = URL.temporaryDirectory.appending(path: "ergon-\(name)-\(UUID())")
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: directory) }
                let toolset = Toolset(name: name, description: name, dynamicTools: try await actions())
                let server = try MCPServer(
                    toolsets: [toolset], exposing: reads, receiptsURL: directory.appending(path: "receipts.jsonl"))
                // Read stdin off the main thread so MainActor work keeps running.
                for try await line in FileHandle.standardInput.bytes.lines {
                    if let response = await server.handle(line) {
                        try FileHandle.standardOutput.write(contentsOf: Data((response + "\n").utf8))
                    }
                }
            } catch {
                FileHandle.standardError.write(Data("\(name) mcp failed: \(error)\n".utf8))
                exit(1)
            }
            exit(0)
        }
        dispatchMain()
    }
}
