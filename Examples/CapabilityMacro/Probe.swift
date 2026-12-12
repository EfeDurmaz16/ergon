import Ergon
import Foundation

@attached(peer, names: suffixed(Tool))
macro Capability(description: String, effect: DynamicTool.Effect) =
    #externalMacro(module: "ReadPlugin", type: "ReadMacro")

@Capability(description: "Count words", effect: .read)
func countWords(text: String) -> Int {
    text.split(whereSeparator: \.isWhitespace).count
}

#if REJECT_WRITES
    @Capability(description: "Unsupported", effect: .irreversible)
    func save(text: String) -> Int { 0 }
#endif

@main
struct Probe {
    @MainActor
    static func main() async throws {
        let folder = URL.temporaryDirectory.appending(path: "macro-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = [Toolset(name: "editor", description: "Text analysis", dynamicTools: [countWordsTool()])]
        let catalog = try CapabilityCatalog(toolsets: tools)
        let entry: Capability? = catalog["countWords"]
        precondition(entry?.effect == .read && entry?.outputSchema == .object(["type": .string("integer")]))
        let engine = try Ergon.localWorkflow(
            toolsets: tools, allowing: ["countWords"], receiptsURL: folder.appending(path: "reads.jsonl"))
        let count = try await engine.invokeTool(named: "countWords", argumentsJSON: #"{"text":"Bir iki üç"}"#)
        precondition(count == "3")
        print("countWords returned \(count).")
    }
}
