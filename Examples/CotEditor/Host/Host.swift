import Ergon
import ErgonMCP
import Foundation

@main
@MainActor
struct Host {
    static func main() async {
        let directory = URL.temporaryDirectory.appending(path: "editor-\(UUID())")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let log = directory.appending(path: "reads.jsonl")
            switch Array(CommandLine.arguments.dropFirst()) {
            case []:
                let server = try MCPServer(
                    actions: EditorActions.tools().flatMap(\.dynamicTools), exposing: Set(EditorActions.names), receiptsURL: log)
                while let line = readLine() {
                    if let response = await server.handle(line) {
                        try FileHandle.standardOutput.write(contentsOf: Data((response + "\n").utf8))
                    }
                }
            case ["--selection"]:
                try await report(receiptsURL: log)
            default:
                throw ErgonError.generation("Expected --selection or no arguments for MCP stdio.")
            }
        } catch {
            FileHandle.standardError.write(Data("Editor analysis failed. \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func report(receiptsURL: URL) async throws {
        let bytes = FileHandle.standardInput.readData(ofLength: EditorActions.limit + 1)
        guard !bytes.isEmpty, bytes.count <= EditorActions.limit, let text = String(data: bytes, encoding: .utf8)
        else { throw ErgonError.generation("Select 1 to 65536 bytes of UTF-8 text.") }
        let engine = try Ergon.localWorkflow(
            toolsets: EditorActions.tools(selection: text), allowing: EditorActions.names, receiptsURL: receiptsURL)
        for try await _ in engine.run("Count the words and inspect the line endings in the selection.") {}

        // Only return actual tool results, even if the model replies with a plausible count.
        let receipts = await engine.receipts()
        let lines = try EditorActions.names.map { name in
            guard let receipt = receipts.last(where: { $0.toolName == name }), receipt.decision == .autoRead,
                case .success(let output) = receipt.outcome
            else { throw ErgonError.generation("Missing result for \(name).") }
            return output
        }
        print(lines.joined(separator: "\n"))
    }
}
