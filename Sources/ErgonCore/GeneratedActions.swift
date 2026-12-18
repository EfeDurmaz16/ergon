import Foundation

/// Validated arguments for an action with any number of fields.
///
/// Generated bindings read their parameters through this type, so a missing required field, an
/// unknown field or a value outside the advertised schema never reaches the original function.
public struct ActionInputs: Sendable {
    public let arguments: ToolArguments

    public func required<T: ActionInput>(_ name: String) throws -> T {
        guard let field = arguments[name], let value = T.decodeActionInput(field) else {
            throw ErgonError.generation("Invalid or missing argument: \(name).")
        }
        return value
    }

    /// Absent and null both mean "use the function's default".
    public func optional<T: ActionInput>(_ name: String) throws -> T? {
        guard let field = arguments[name], field != .null else { return nil }
        guard let value = T.decodeActionInput(field) else {
            throw ErgonError.generation("Invalid argument: \(name).")
        }
        return value
    }
}

extension SchemaProperty {
    /// One input field for a generated binding.
    public static func input<T: ActionInput>(
        _ name: String, _ type: T.Type, description: String? = nil, optional: Bool = false,
        limits: InputLimits = .none
    ) -> SchemaProperty {
        SchemaProperty(
            name: name, description: description ?? name, schema: type.actionInputSchema, isOptional: optional,
            limits: limits)
    }

    /// A string field limited to a closed set, for enums with String raw values.
    public static func choice(
        _ name: String, _ values: [String], description: String? = nil, optional: Bool = false,
        limits: InputLimits = .none
    ) -> SchemaProperty {
        SchemaProperty(
            name: name, description: description ?? name, schema: .string(oneOf: values), isOptional: optional,
            limits: limits)
    }
}

extension DynamicTool {
    /// A read with any number of fields. `ergon add` generates these.
    public static func read<Output: ActionOutput>(
        _ name: String, description: String, inputs: [SchemaProperty],
        run: @escaping @Sendable (ActionInputs) async throws -> Output
    ) -> Self {
        generated(name, description, inputs, preview: nil, run: run)
    }

    /// A write with any number of fields. The preview is pure; the handler runs only after approval.
    public static func approvalRequired<Output: ActionOutput>(
        _ name: String, description: String, inputs: [SchemaProperty],
        preview: @escaping @Sendable (ActionInputs) -> ActionPreview,
        run: @escaping @Sendable (ActionInputs) async throws -> Output
    ) -> Self {
        generated(name, description, inputs, preview: preview, run: run)
    }

    private static func generated<Output: ActionOutput>(
        _ name: String, _ description: String, _ fields: [SchemaProperty],
        preview: (@Sendable (ActionInputs) -> ActionPreview)?,
        run: @escaping @Sendable (ActionInputs) async throws -> Output
    ) -> Self {
        let known = Set(fields.map(\.name))
        let required = Set(fields.filter { !$0.isOptional }.map(\.name))
        let schema = ErgonSchema.object(name: name, properties: fields).jsonSchema
        let limited = fields.contains { !$0.limits.isEmpty }
        return Self(
            name: name, description: description, arguments: fields,
            effect: preview == nil ? .read : .irreversible, outputSchema: Output.actionOutputSchema
        ) { arguments in
            let keys = Set(arguments.fields.keys)
            guard keys.isSubset(of: known), required.isSubset(of: keys) else {
                throw ErgonError.generation("Unexpected or missing arguments.")
            }
            // The same check the MCP server makes, for hosts that call the action another way.
            // Null means "use the default" here, as in `ActionInputs.optional`.
            if limited, let problem = InputValidation.violation(arguments.fields.filter { $0.value != .null }, schema: schema) {
                throw InputRejected(problem)
            }
            let inputs = ActionInputs(arguments: arguments)
            return Call(
                preview: { preview?(inputs) ?? ActionPreview(title: name, detail: arguments.jsonString) },
                execute: { try encode(try await run(inputs), approved: preview != nil) })
        }
    }

    package static func encode<Output: ActionOutput>(_ output: Output, approved: Bool) throws -> String {
        // A plain String is the text itself. `String?` is JSON, so `"null"` and `null` stay apart.
        if !(Output.self is OptionalOutput.Type), let text = output as? String { return text }
        do {
            let bytes = try JSONEncoder().encode(output)
            return String(decoding: bytes, as: UTF8.self)
        } catch {
            // An approved handler has already succeeded. A failed receipt would allow a retry.
            if approved { return "Action completed. Result encoding failed." }
            throw ErgonError.generation("Result encoding failed.")
        }
    }
}
