import Ergon
import ErgonTools
import Foundation
import Testing

@available(macOS 26.0, iOS 26.1, *)
private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct LiveServiceTests {
    @available(macOS 26.0, iOS 26.1, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_LIVE_GITHUB"] == "1"))
    @MainActor func searchPublicSwiftRepository() async throws {
        let toolkit = try #require(ErgonToolkit.gitHub())
        let search = try #require(toolkit.dynamicTools.first { $0.name == "searchRepositories" })
        try #require(search.effect == .read)

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // The convenience toolkit uses URLSession.shared. Inject an isolated
        // transport into the same descriptor and pin the entire public request.
        let descriptor = try bundledService(named: "github")
        try #require(descriptor.authentication == .none)
        let tools = descriptor.tools { request in
            let endpoint = "https://api.github.com/search/repositories"
            let query = "?order=desc&per_page=5&q=repo:swiftlang/swift&sort=stars"
            try #require(request.url?.absoluteString == endpoint + query)
            try #require(request.httpMethod == "GET")
            try #require(request.httpBody == nil && request.httpBodyStream == nil)
            let headers = (request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() }
            try #require(Set(headers) == ["accept", "x-github-api-version"])
            var anonymous = request
            anonymous.setValue("Ergon-LiveServiceTests", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: anonymous)
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            return (data, response)
        }
        let tool = try #require(tools.first { $0.name == search.name })
        try #require(tool.effect == .read)

        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try Ergon(tools: [], dynamicTools: [tool], receiptsURL: dir.appending(path: "test.jsonl"))
        let result = try await engine.invokeTool(named: tool.name, argumentsJSON: #"{"query":"repo:swiftlang/swift"}"#)
        #expect(result.hasPrefix("1. Repo: swiftlang/swift, Stars: "))
        let receipts = await engine.receipts()
        #expect(receipts.map(\.toolName) == [tool.name])
        #expect(receipts.map(\.decision) == [.autoRead])
    }
}
