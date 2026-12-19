import Foundation

/// Validated arguments for an action with any number of fields.
///
/// Generated bindings read their parameters through this type, so a missing required field, an
/// unknown field or a value outside the advertised schema never reaches the original function.
public struct ActionInputs: Sendable {
    /// The arguments as the client sent them, after they passed the schema.
    public let arguments: ToolArguments
    /// The published schema of each field, for values decoded as whole objects.
    let schemas: [String: JSONValue]
    let definitions: [String: JSONValue]

    /// The per-field schemas and shared definitions of a rendered input schema.
    static func parts(of schema: JSONValue) -> (schemas: [String: JSONValue], definitions: [String: JSONValue]) {
        guard case .object(let root) = schema else { return ([:], [:]) }
        var schemas: [String: JSONValue] = [:]
        var definitions: [String: JSONValue] = [:]
        if case .object(let properties) = root["properties"] { schemas = properties }
        if case .object(let found) = root["$defs"] { definitions = found }
        return (schemas, definitions)
    }

    init(arguments: ToolArguments, schemas: [String: JSONValue] = [:], definitions: [String: JSONValue] = [:]) {
        self.arguments = arguments
        self.schemas = schemas
        self.definitions = definitions
    }

    /// The value of a required field. Throws when the field is missing or is not a `T`.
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

    /// A `Decodable` value, such as a Codable struct or an array of them, from a field whose
    /// schema is an object. The field has already passed the published schema, so a failure
    /// here means the type decodes differently from its stored properties.
    public func decoded<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        guard let field = arguments[name], field != .null else {
            throw ErgonError.generation("Invalid or missing argument: \(name).")
        }
        return try decode(field, name)
    }

    /// Absent and null both mean "use the function's default".
    public func decodedIfPresent<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let field = arguments[name], field != .null else { return nil }
        return try decode(field, name)
    }

    private func decode<T: Decodable>(_ field: JSONValue, _ name: String) throws -> T {
        let value = schemas[name].map { ActionCoding.normalized(field, schema: $0, definitions: definitions) } ?? field
        do {
            return try ActionCoding.decode(T.self, from: value)
        } catch let error as DecodingError {
            throw InputRejected("\(name) could not be read\(ActionCoding.location(of: error)).")
        }
    }
}

/// How argument objects are decoded and results are encoded: dates as ISO 8601 text, the same
/// form `Date` takes as a single argument.
package enum ActionCoding {
    package static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = ActionValue.date(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date.")
            }
            return date
        }
        let bytes = try JSONSerialization.data(withJSONObject: value.foundationValue, options: [.fragmentsAllowed])
        return try decoder.decode(type, from: bytes)
    }

    /// The result as text: a string result as it is, anything else as JSON.
    package static func text<Output: ActionOutput>(_ output: Output) throws -> String {
        // Only a plain String: an optional String is JSON, so that nil can be `null`.
        if Output.self == String.self, let text = output as? String { return text }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(ActionValue.text(date))
        }
        let bytes = try encoder.encode(output)
        if case .object(let fields) = Output.actionOutputSchema, fields["type"] == .string("string") {
            return try JSONDecoder().decode(String.self, from: bytes)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `value` with every absolute file path in a URL field rewritten as a `file:` URL, so a
    /// URL inside an object reads the same way as a URL argument on its own.
    package static func normalized(_ value: JSONValue, schema: JSONValue, definitions: [String: JSONValue], depth: Int = 0) -> JSONValue {
        guard case .object(let field) = schema, depth <= 12 else { return value }
        if let reference = field["$ref"]?.stringValue, reference.hasPrefix("#/$defs/"),
            case .object(let target) = definitions[String(reference.dropFirst("#/$defs/".count))],
            case .object(let properties) = target["properties"], case .object(let object) = value {
            return .object(Dictionary(uniqueKeysWithValues: object.map { key, element in
                (key, properties[key].map { normalized(element, schema: $0, definitions: definitions, depth: depth + 1) } ?? element)
            }))
        }
        if case .array(let items) = value, let item = field["items"] {
            return .array(items.map { normalized($0, schema: item, definitions: definitions, depth: depth + 1) })
        }
        if field["format"] == .string(StringFormat.uriReference.rawValue), case .string(let text) = value,
            text.hasPrefix("/"), let url = ActionValue.url(text) {
            return .string(url.absoluteString)
        }
        return value
    }

    /// Where a decoding error happened, as field names only. Values are never included.
    package static func location(of error: DecodingError) -> String {
        let context: DecodingError.Context?
        switch error {
        case .keyNotFound(let key, let found):
            let path = (found.codingPath.map(\.stringValue) + [key.stringValue]).joined(separator: ".")
            return ": missing \(path)"
        case .typeMismatch(_, let found), .valueNotFound(_, let found), .dataCorrupted(let found): context = found
        @unknown default: context = nil
        }
        let path = context?.codingPath.map(\.stringValue).joined(separator: ".") ?? ""
        return path.isEmpty ? "" : ": check \(path)"
    }
}

extension SchemaProperty {
    /// An object field, such as a Codable struct, described by its properties. Read it with
    /// ``ActionInputs/decoded(_:as:)``.
    public static func object(
        _ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false
    ) -> SchemaProperty {
        SchemaProperty(
            name: name, description: description ?? name, schema: .object(name: type, properties: properties),
            isOptional: optional)
    }

    /// A list of objects of one type.
    public static func objects(
        _ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false,
        limits: InputLimits = .none
    ) -> SchemaProperty {
        SchemaProperty(
            name: name, description: description ?? name, schema: .array(of: .object(name: type, properties: properties)),
            isOptional: optional, limits: limits)
    }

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
        // Objects are decoded whole, so the document check is what holds them to the schema.
        let limited = fields.contains { !$0.limits.isEmpty || $0.schema.containsObject }
        let (schemas, definitions) = ActionInputs.parts(of: schema)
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
            let inputs = ActionInputs(arguments: arguments, schemas: schemas, definitions: definitions)
            return Call(
                preview: { preview?(inputs) ?? ActionPreview(title: name, detail: arguments.jsonString) },
                execute: { try encode(try await run(inputs), approved: preview != nil) })
        }
    }

    package static func encode<Output: ActionOutput>(_ output: Output, approved: Bool) throws -> String {
        // A plain String is the text itself. `String?` is JSON, so `"null"` and `null` stay apart.
        if !(Output.self is OptionalOutput.Type), let text = output as? String { return text }
        do {
            return try ActionCoding.text(output)
        } catch {
            // An approved handler has already succeeded. A failed receipt would allow a retry.
            if approved { return "Action completed. Result encoding failed." }
            throw ErgonError.generation("Result encoding failed.")
        }
    }
}
