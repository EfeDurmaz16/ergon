import ErgonCore
import Foundation
import Testing

@testable import Ergon
@testable import ErgonTools

/// ErgonCore renders JSON Schema without FoundationModels. MCP clients saw the
/// GenerationSchema encoding before the split, so the two must stay identical.
struct JSONSchemaParityTests {
    @available(macOS 26.0, iOS 26.1, *)
    private func encoded(_ schema: ErgonSchema) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(generationSchema(for: schema)))
    }

    private static let inner = ErgonSchema.object(name: "inner", properties: [
        SchemaProperty(name: "x", description: "X", schema: .integer(minimum: nil, maximum: nil)),
        SchemaProperty(name: "deep", description: "D", schema: .object(name: "deeper", properties: [
            SchemaProperty(name: "z", description: "Z", schema: .string(oneOf: ["a"]), isOptional: true),
        ])),
    ])

    /// macOS 26 encodes string choices as `anyOf` with `$defs` references; macOS 27 and later encode
    /// them as a plain `enum`, which is what ErgonCore renders and MCP clients read. Parity is only
    /// meaningful against the encoder ErgonCore follows.
    static let plainEnumEncoder = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

    @available(macOS 26.0, iOS 26.1, *)
    @Test(.enabled(if: plainEnumEncoder, "macOS 26 encodes choices as anyOf; ErgonCore follows macOS 27"), arguments: [
        ErgonSchema.object(name: "empty", properties: []),
        .object(name: "scalars", properties: [
            SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: [])),
            SchemaProperty(name: "choice", description: "Pick", schema: .string(oneOf: ["a", "b"])),
            SchemaProperty(name: "n", description: "num", schema: .number(minimum: nil, maximum: nil)),
            SchemaProperty(name: "nr", description: "range", schema: .number(minimum: 0.5, maximum: 2)),
            SchemaProperty(name: "i", description: "int", schema: .integer(minimum: nil, maximum: nil)),
            SchemaProperty(name: "ir", description: "int range", schema: .integer(minimum: 1, maximum: 9), isOptional: true),
            SchemaProperty(name: "b", description: "bool", schema: .boolean),
        ]),
        .object(name: "nested", properties: [
            SchemaProperty(name: "list", description: "L", schema: .array(of: .string(oneOf: []))),
            SchemaProperty(name: "enums", description: "E", schema: .array(of: .string(oneOf: ["p", "q"]))),
            SchemaProperty(name: "objs", description: "O", schema: .array(of: inner)),
            SchemaProperty(name: "obj", description: "OO", schema: inner, isOptional: true),
        ]),
    ])
    func matchesGenerationSchema(_ schema: ErgonSchema) throws {
        let apple = try encoded(schema)
        #expect(schema.jsonSchema == apple, "ergon \(schema.jsonSchema.jsonString) apple \(apple.jsonString)")
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func matchesTheCatalogForEveryBundledDynamicTool() throws {
        let toolsets = ErgonToolkit.allToolsets()
        let catalog = try CapabilityCatalog(toolsets: toolsets)
        let tools = toolsets.flatMap(\.dynamicTools)
        #expect(!tools.isEmpty)
        for tool in tools {
            #expect(catalog[tool.name]?.inputSchema == tool.schema.jsonSchema, "\(tool.name)")
        }
    }
}
