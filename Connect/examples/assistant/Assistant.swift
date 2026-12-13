import Ergon
import Foundation

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

private struct Gateway: Sendable {
    let origin: URL
    let token: String

    init() throws {
        let env = ProcessInfo.processInfo.environment
        let url = env["ERGON_URL"] ?? "http://127.0.0.1:4783"
        guard url.wholeMatch(of: #/http://127\.0\.0\.1:[0-9]{1,5}/#) != nil,
            let origin = URL(string: url), let port = origin.port, (1...65535).contains(port),
            let token = env["ERGON_CLIENT_TOKEN"], token.wholeMatch(of: /[a-zA-Z0-9]{32,256}/) != nil
        else { throw ErgonError.generation("Check the loopback URL and client token.") }
        self.origin = origin
        self.token = token
    }

    func post(_ route: String, _ body: [String: JSONValue]) async throws -> JSONValue {
        var request = URLRequest(url: origin.appending(path: "v1").appending(path: route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(JSONValue.object(body).jsonString.utf8)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 50
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "application/json"
        else { throw ErgonError.generation("Gateway rejected \(route).") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_048_576 else { throw ErgonError.generation("Oversized reply.") }
            data.append(byte)
        }
        guard let text = String(data: data, encoding: .utf8), let json = JSONValue(jsonString: text)
        else { throw ErgonError.generation("Invalid JSON.") }
        return json
    }

    // Pin the trusted contract and supply our own description to the model.
    func discover() async throws -> DynamicTool {
        let expected: JSONValue = .object([
            "type": .string("object"), "required": .array([.string("query")]),
            "properties": .object(["query": .object(["type": .string("string")])]),
            "additionalProperties": .bool(false),
        ])
        guard case .object(let catalog) = try await post("apps", [:]),
            case .array(let apps) = catalog["apps"],
            case .array(let tools) = Self.unique(apps, "appId", "books")?["tools"],
            let search = Self.unique(tools, "name", "searchBooks"),
            search["effect"] == .string("read"), search["inputSchema"] == expected
        else { throw ErgonError.generation("Expected books.searchBooks is missing or incompatible.") }

        return DynamicTool.read(
            "searchBooks", description: "Find a book by a keyword in its title.", argument: "query"
        ) { (query: String) in
            guard query == "Swift" else { throw ErgonError.generation("Unexpected demo query.") }
            let result = try await post(
                "call",
                [
                    "appId": .string("books"), "name": .string("searchBooks"), "readOnly": .bool(true),
                    "arguments": .object(["query": .string(query)]),
                ])
            guard case .object(let fields) = result, fields.count == 1,
                let title = fields["value"]?.stringValue, title == "Swift by Example"
            else {
                throw ErgonError.generation("Unexpected demo result.")
            }
            return title
        }
    }

    static func unique(_ values: [JSONValue], _ key: String, _ id: String) -> [String: JSONValue]? {
        let matches = values.compactMap { value -> [String: JSONValue]? in
            guard case .object(let fields) = value, fields[key] == .string(id) else { return nil }
            return fields
        }
        return matches.count == 1 ? matches.first : nil
    }
}

@main
struct Assistant {
    @MainActor
    static func main() async {
        do {
            let search = try await Gateway().discover()
            guard Ergon.availability == .ready else { throw ErgonError.generation("Local model unavailable.") }
            let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let engine = try Ergon.localWorkflow(
                toolsets: [Toolset(name: "books", description: "Connected bookshelf", dynamicTools: [search])],
                allowing: ["searchBooks"], receiptsURL: directory.appending(path: "search.jsonl"))
            for try await _ in engine.run("Search my bookshelf for the keyword Swift and return the matching title.") {}
            let receipts = await engine.receipts()
            guard receipts.count == 1, let read = receipts.first, read.toolName == "searchBooks",
                read.decision == .autoRead, read.outcome == .success("Swift by Example")
            else { throw ErgonError.generation("Expected one successful read receipt.") }
            print("On-device model verified books.searchBooks through the gateway. Swift by Example")
        } catch {
            FileHandle.standardError.write(Data("Assistant check failed. \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
