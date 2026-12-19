import Foundation
import FoundationModels

/// Renders an ``ErgonSchema`` into what FoundationModels constrains generation
/// with. This function is the entire Apple-specific surface of the data-driven
/// catalog: another backend implements the same mapping against its own
/// grammar, and nothing else has to change.
@available(macOS 26.0, iOS 26.1, *)
func generationSchema(for schema: ErgonSchema) throws -> GenerationSchema {
    try GenerationSchema(root: dynamicSchema(for: schema, named: "arguments"), dependencies: [])
}

@available(macOS 26.0, iOS 26.1, *)
private func dynamicSchema(for schema: ErgonSchema, named name: String) -> DynamicGenerationSchema {
    switch schema {
    case .string(let choices):
        // A closed set becomes an anyOf, which the runtime enforces during
        // decoding. Left as free text, the model invents a fourth option.
        return choices.isEmpty
            ? DynamicGenerationSchema(type: String.self)
            : DynamicGenerationSchema(name: name, anyOf: choices)
    case .formatted:
        // The on-device model writes free text; the format is checked when the call arrives.
        return DynamicGenerationSchema(type: String.self)
    case .number(let minimum, let maximum):
        guard let minimum, let maximum else { return DynamicGenerationSchema(type: Double.self) }
        return DynamicGenerationSchema(type: Double.self, guides: [.range(minimum...maximum)])
    case .integer(let minimum, let maximum):
        guard let minimum, let maximum else { return DynamicGenerationSchema(type: Int.self) }
        return DynamicGenerationSchema(type: Int.self, guides: [.range(minimum...maximum)])
    case .boolean:
        return DynamicGenerationSchema(type: Bool.self)
    case .array(let element):
        return DynamicGenerationSchema(arrayOf: dynamicSchema(for: element, named: name + "Item"))
    case .object(let objectName, let properties):
        return DynamicGenerationSchema(
            name: objectName,
            properties: properties.map {
                DynamicGenerationSchema.Property(
                    name: $0.name,
                    description: $0.description,
                    schema: dynamicSchema(for: $0.schema, named: $0.name),
                    isOptional: $0.isOptional)
            })
    }
}

/// Wraps a ``DynamicTool`` for the session. Arguments stay as
/// `GeneratedContent` and are decoded to ``ToolArguments`` here, so the tool
/// itself never touches a FoundationModels type.
@available(macOS 26.0, iOS 26.1, *)
final class DynamicGate: FoundationModels.Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    private let tool: DynamicTool
    private let schema: GenerationSchema
    private let stage: StageCallback
    private let record: ReadRecordCallback
    private let autoRun: AutoRunCallback

    init(
        _ tool: DynamicTool,
        stage: @escaping StageCallback,
        record: @escaping ReadRecordCallback,
        autoRun: @escaping AutoRunCallback
    ) throws {
        if tool.outputSchema != nil, !CapabilityCatalog.valid(tool.schema) {
            throw CapabilityCatalog.CatalogError.invalidSchema(tool.name)
        }
        self.tool = tool
        self.schema = try generationSchema(for: tool.schema)
        self.stage = stage
        self.record = record
        self.autoRun = autoRun
    }

    var name: String { tool.name }
    var description: String { tool.description }
    var parameters: GenerationSchema { schema }
    var includesSchemaInInstructions: Bool { true }

    func call(arguments content: GeneratedContent) async throws -> String {
        let json = content.jsonString
        let decoded: ToolArguments
        if case .object(let fields) = JSONValue(jsonString: json) {
            decoded = ToolArguments(fields)
        } else if tool.outputSchema == nil {
            decoded = ToolArguments([:])
        } else {
            throw ErgonError.generation("Expected an arguments object.")
        }
        let call = try tool.prepare(decoded)

        switch tool.effect {
        case .read:
            let start = ContinuousClock.now
            do {
                let output = try await call.execute()
                await record(tool.name, json, .success(output), latencyMS(since: start))
                return output
            } catch {
                await record(tool.name, json, .failure(String(describing: error)), latencyMS(since: start))
                throw error
            }

        case .irreversible:
            _ = await stage(
                StagedAction(
                    toolName: tool.name,
                    preview: call.preview(),
                    isReversible: false,
                    argumentsJSON: json,
                    execute: call.execute))
            return
                "NOT DONE. Nothing happened yet. This only asked the user to approve. Reply with one short sentence saying it is waiting for their approval."

        case .reversible:
            guard let undo = tool.undoRun else {
                throw ErgonError.generation("\(tool.name) is reversible but has no undo")
            }
            return try await autoRun(
                AutoAction(
                    toolName: tool.name,
                    preview: call.preview(),
                    argumentsJSON: json,
                    execute: call.execute,
                    undo: { try await undo(decoded) }))
        }
    }
}
