# Import selected OpenAPI reads

Use a reviewed [OpenAPI 3.0](https://spec.openapis.org/oas/v3.0.4.html) or [3.1](https://spec.openapis.org/oas/v3.1.2.html) JSON document. The host chooses the HTTPS base URL, the exact GET paths that can run without approval, and which response fields reach the model. Import reads only the supplied text.

## Try it offline

The example exercises the same gate as a model tool call. The transport returns a local fixture, so no HTTP request leaves the process.

```swift
import Ergon
import Foundation

let spec = """
{
  "openapi": "3.1.0",
  "info": {"title": "Library", "version": "1"},
  "paths": {
    "/search": {"get": {
      "operationId": "searchBooks", "summary": "Find books by title",
      "parameters": [
        {"name": "q", "in": "query", "required": true, "schema": {"type": "string"}}
      ],
      "responses": {"200": {"description": "Matching books"}}
    }}
  }
}
"""
let titles = ResponseProjection(itemsPath: "books", fields: [.init(label: "Title", path: "title")])
let service = try ServiceDescriptor(
    openAPI: spec, baseURL: URL(string: "https://books.example/v1")!, reads: ["/search": titles])
let tools = service.tools { request in
    guard let url = request.url, url.absoluteString == "https://books.example/v1/search?q=blue%20sky",
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badURL) }
    return (Data(#"{"books":[{"title":"Clouds","ignored":"Hidden"}]}"#.utf8), response)
}
let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let engine = try Ergon(tools: [], dynamicTools: tools, receiptsURL: directory.appending(path: "test.jsonl"))
let result = try await engine.invokeTool(named: "searchBooks", argumentsJSON: #"{"q":"blue sky"}"#)
print(result) // 1. Title: Clouds
```

Run `swift test --filter OpenAPITests` for the integration and rejection cases.

## Supported subset

- Provide `info.title`, `paths` and at least one selected read. Omit `servers` or supply one fixed server whose URL exactly matches the host value.
- Each selected path must have a GET with a unique `operationId`. Path segments allow ASCII letters, digits, underscores, hyphens and tildes. Unselected paths and other methods are ignored.
- Use operation-level query parameters with inline scalar schemas. Supported types are string, boolean, integer and number. The only supported constraint is a string enum. Tool and parameter names start with an ASCII letter or underscore, followed by up to 63 ASCII letters, digits or underscores.
- Selected operations with unsupported request features such as authentication requirements, references, path parameters, request bodies or server overrides fail the whole import with `DescriptorError`. Response schemas are ignored. Supply a projection for each selected path and expect a JSON response.
- The HTTP executor checks arguments before building a request, including direct JSON calls. Omit optional fields instead of sending `null`. Missing required fields, unexpected keys, type mismatches and invalid enum values return a request construction error without calling the transport.

## Before using a network transport

Review the operation descriptions and confirm each selected endpoint is safe to call automatically. Only use public, non-sensitive queries. Tool descriptions reach the model, and arguments and projected results can appear in receipts. The importer does not validate the full specification or enforce network policy. The host controls transport, including redirect and cookie handling. Calling `service.tools()` uses the existing URLSession transport when tools execute.
