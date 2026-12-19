import ErgonMCP
import Foundation
import Testing

@MainActor
struct ReceiptContentTests {
    let secret = "clipboard-secret-4711"

    func session(_ content: ReceiptContent) async throws -> (log: String, read: String?, write: String?, name: String?) {
        let log = URL.temporaryDirectory.appending(path: "ergon-digest-\(UUID()).jsonl")
        let secret = secret
        let read = DynamicTool.read("peek", description: "p", inputs: [.input("q", String.self)]) { inputs in
            let q: String = try inputs.required("q")
            return "\(q):\(secret)"
        }
        let write = DynamicTool.approvalRequired(
            "paste", description: "w", inputs: [.input("text", String.self)],
            preview: { _ in ActionPreview(title: "paste", detail: "") }
        ) { inputs in
            let text: String = try inputs.required("text")
            return "pasted \(text)"
        }
        let server = try MCPServer(
            name: "Clipper", actions: [read, write], exposing: ["peek"], allowingWrites: ["paste"], receiptsURL: log,
            receiptContent: content
        ) { _ in true }
        let initialized = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        func text(_ line: String?) -> String? {
            guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)),
                case .object(let result)? = response["result"], case .array(let items)? = result["content"],
                case .object(let first)? = items.first
            else { return nil }
            return first["text"]?.stringValue
        }
        let r = await server.handle(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"peek","arguments":{"q":"\#(secret)"}}}"#)
        let w = await server.handle(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"paste","arguments":{"text":"\#(secret)"}}}"#)
        guard case .object(let response)? = initialized.flatMap(JSONValue.init(jsonString:)),
            case .object(let result)? = response["result"], case .object(let info)? = result["serverInfo"]
        else { return ("", nil, nil, nil) }
        return (try String(contentsOf: log, encoding: .utf8), text(r), text(w), info["name"]?.stringValue)
    }

    @Test func digestReceiptsNeverHoldTheUsersData() async throws {
        let run = try await session(.digests)
        #expect(!run.log.isEmpty)
        #expect(!run.log.contains(secret))
        // The client still gets the real results.
        #expect(run.read == "\(secret):\(secret)")
        #expect(run.write == "pasted \(secret)")
        #expect(run.name == "Clipper")
    }

    @Test func fullReceiptsKeepPlainText() async throws {
        let run = try await session(.full)
        #expect(run.log.contains(secret))
        #expect(run.write == "pasted \(secret)")
    }
}
