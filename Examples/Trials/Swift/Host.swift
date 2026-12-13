import Ergon
import ErgonMCP
import Foundation

@main @MainActor
struct Host {
    static func main() async throws {
        #if CotEditor
        let name = "encodeComponent"
        let tool = DynamicTool.read(name, description: "Percent-encode a URL component.", argument: "text") {
            (text: String) in text.urlPercentEncoded
        }
        #elseif IINA
        let name = "matchesAspect"
        let tool = DynamicTool.read(name, description: "Check IINA aspect ratio syntax.", argument: "text") {
            (text: String) in
            guard text.utf8.count <= 64, text.utf8.allSatisfy({ $0 < 128 }) else {
                throw ErgonError.generation("Expected a short ASCII ratio.")
            }
            return Regex.aspect.matches(text)
        }
        #elseif Maccy
        let name = "shortenTitle"
        let tool = DynamicTool.read(name, description: "Return the first five characters.", argument: "text") {
            (text: String) in text.shortened(to: 5)
        }
        #elseif Rectangle
        let name = "uniqueTitles"
        let tool = DynamicTool.read(name, description: "Deduplicate comma-separated titles in order.", argument: "text") {
            (text: String) in text.split(separator: ",").uniqueMap { String($0) }.joined(separator: ",")
        }
        #endif

        let group = Toolset(name: "trial", description: "Synthetic input only", dynamicTools: [tool])
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try MCPServer(
            toolsets: [group], exposing: [name], receiptsURL: directory.appending(path: "reads.jsonl"))
        while let line = readLine() {
            if let reply = await server.handle(line) {
                try FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
            }
        }
    }
}
