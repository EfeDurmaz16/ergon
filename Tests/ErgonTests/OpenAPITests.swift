import Foundation
import Testing

@testable import Ergon

struct OpenAPITests {
    private let base = URL(string: "https://books.example/v1")!
    private let titles = ResponseProjection(itemsPath: "books", fields: [.init(label: "Title", path: "title")])
    private let spec = """
        {
          "openapi": "3.1.0", "info": {"title": "Library", "version": "1"},
          "servers": [{"url": "https://books.example/v1"}],
          "paths": {
            "/search": {"get": {
              "operationId": "searchBooks", "summary": "Find books",
              "parameters": [
                {"name":"q","in":"query","required":true,"schema":{"type":"string"}},
                {"name":"kind","in":"query","schema":{"type":"string","enum":["art","history"]}}
              ],
              "responses": {"200": {"description": "Matches"}}
            }},
            "/purge": {"post": {"operationId": "purge", "responses": {"204": {"description": "Deleted"}}}}
          }
        }
        """

    @available(macOS 26.0, iOS 26.1, *)
    @Test @MainActor func importsOnlySelectedReadsAndProjectsTheirResults() async throws {
        let descriptor = try ServiceDescriptor(openAPI: spec, baseURL: base, reads: ["/search": titles])
        #expect(descriptor.name == "Library")
        #expect(descriptor.operations.map(\.name) == ["searchBooks"])
        let operation = try #require(descriptor.operations.first)
        #expect(operation.effect == .read)
        #expect(operation.parameters.map(\.property.isOptional) == [false, true])
        #expect(operation.parameters.last?.property.schema == .string(oneOf: ["art", "history"]))
        let tools = descriptor.tools { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.absoluteString == "https://books.example/v1/search?q=blue%20sky")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"books":[{"title":"Clouds","ignored":"Hidden"}]}"#.utf8), response)
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try Ergon(tools: [], dynamicTools: tools, receiptsURL: dir.appending(path: "test.jsonl"))
        let result = try await engine.invokeTool(named: "searchBooks", argumentsJSON: #"{"q":"blue sky"}"#)
        #expect(result == "1. Title: Clouds")
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func requiresAHostPinnedBaseAndLiteralReadPaths() {
        for address in ["http://books.example", "https://user@books.example", "https://books.example?token=x"] {
            let document = spec.replacingOccurrences(of: base.absoluteString, with: address)
            #expect(throws: DescriptorError.self) {
                try ServiceDescriptor(openAPI: document, baseURL: URL(string: address)!, reads: ["/search": titles])
            }
        }
        for path in ["/item/{id}", "/../search", "/search?q=x", "//search", "/%2e%2e/search"] {
            let document = spec.replacingOccurrences(of: "/search", with: path)
            #expect(throws: DescriptorError.self) {
                try ServiceDescriptor(openAPI: document, baseURL: base, reads: [path: titles])
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test @MainActor func invalidCallsNeverReachTransport() async throws {
        let descriptor = try ServiceDescriptor(openAPI: spec, baseURL: base, reads: ["/search": titles])
        let tools = descriptor.tools { _ in
            Issue.record("Invalid arguments reached the HTTP transport")
            throw CancellationError()
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try Ergon(tools: [], dynamicTools: tools, receiptsURL: dir.appending(path: "test.jsonl"))
        for input in [
            "{}", #"{"q":null}"#, #"{"q":42}"#, #"{"q":{"invalid":true}}"#,
            #"{"q":"sky","kind":null}"#, #"{"q":"sky","kind":"other"}"#, #"{"q":"sky","extra":true}"#,
        ] {
            let result = try await engine.invokeTool(named: "searchBooks", argumentsJSON: input)
            #expect(result.hasPrefix("Could not build the request"), "Unexpected result for \(input)")
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func refusesUnsupportedSelectionsInsteadOfImportingPartialTools() {
        for path in ["/purge", "/missing"] {
            #expect(throws: DescriptorError.self) {
                try ServiceDescriptor(openAPI: spec, baseURL: base, reads: ["/search": titles, path: titles])
            }
        }
        for (needle, replacement) in [
            ("3.1.0", "3.2.0"),
            ("books.example", "another.example"),
            (#""paths":"#, #""security":[{"secret":[]}],"paths":"#),
            (#""summary":"#, #""requestBody":{},"summary":"#),
            (#""summary":"#, #""security":[{}],"summary":"#),
            (#""summary":"#, #""servers":[],"summary":"#),
            (#""query""#, #""header""#),
            (#""kind""#, #""q""#),
            (#""type":"string""#, #""type":"array""#),
            (#""type":"string""#, ##""$ref":"#/components/schemas/Query""##),
            (#""enum""#, #""pattern""#),
        ] {
            let document = spec.replacingOccurrences(of: needle, with: replacement)
            #expect(throws: DescriptorError.self) {
                try ServiceDescriptor(openAPI: document, baseURL: base, reads: ["/search": titles])
            }
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func projectsNumbersOutsideTheIntegerRange() throws {
        let descriptor = try ServiceDescriptor(openAPI: spec, baseURL: base, reads: ["/search": titles])
        let executor = HTTPExecutor(
            service: descriptor, operation: try #require(descriptor.operations.first),
            credentials: InMemoryCredentials([:]), transport: { _ in throw CancellationError() })
        let payload = try #require(JSONValue(jsonString: #"{"books":[{"title":1e30}]}"#))
        #expect(executor.project(payload) == "1. Title: 1e+30")
    }
}
