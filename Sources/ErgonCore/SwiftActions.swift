import Foundation

/// A result whose JSON representation can be described before running the action.
public protocol ActionOutput: Encodable, Sendable {
    /// The JSON Schema of the encoded value, published as the tool's output schema.
    static var actionOutputSchema: JSONValue { get }
}

/// One required field. Decoding must be pure and reject values outside the advertised schema.
public protocol ActionInput: ActionOutput {
    /// What kind of argument this type is, published in the tool's input schema.
    static var actionInputSchema: ErgonSchema { get }
    /// The value for an argument a client sent, or nil when it is not one this type accepts.
    static func decodeActionInput(_ value: JSONValue) -> Self?
}

extension String: ActionInput {
    public static var actionInputSchema: ErgonSchema { .string(oneOf: []) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("string")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? { value.stringValue }
}

extension Bool: ActionInput {
    public static var actionInputSchema: ErgonSchema { .boolean }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("boolean")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? { value.boolValue }
}

extension Int: ActionInput {
    public static var actionInputSchema: ErgonSchema { .integer(minimum: nil, maximum: nil) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("integer")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? {
        guard let number = value.doubleValue, abs(number) <= 9_007_199_254_740_991 else { return nil }
        return Int(exactly: number)
    }
}

extension Double: ActionInput {
    public static var actionInputSchema: ErgonSchema { .number(minimum: nil, maximum: nil) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("number")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? {
        guard let number = value.doubleValue, number.isFinite else { return nil }
        return number
    }
}

/// An ISO 8601 date and time with a time zone, such as `2026-12-18T09:30:00Z`. Results are
/// written in UTC.
extension Date: ActionInput {
    public static var actionInputSchema: ErgonSchema { .formatted(.dateTime) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("string")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? { value.stringValue.flatMap(ActionValue.date) }
}

/// A URL with a scheme, or an absolute file path, which becomes a file URL.
extension URL: ActionInput {
    public static var actionInputSchema: ErgonSchema { .formatted(.uriReference) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("string")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? { value.stringValue.flatMap(ActionValue.url) }
}

extension UUID: ActionInput {
    public static var actionInputSchema: ErgonSchema { .formatted(.uuid) }
    public static var actionOutputSchema: JSONValue { .object(["type": .string("string")]) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? { value.stringValue.flatMap(UUID.init(uuidString:)) }
}

extension Array: ActionOutput where Element: ActionOutput {
    public static var actionOutputSchema: JSONValue {
        .object(["type": .string("array"), "items": Element.actionOutputSchema])
    }
}

/// A result that may be missing, such as `String?`. `nil` is JSON `null`; the schema allows it.
extension Optional: ActionOutput where Wrapped: ActionOutput {
    public static var actionOutputSchema: JSONValue {
        guard case .object(var fields) = Wrapped.actionOutputSchema, case .string(let type)? = fields["type"] else {
            return .object(["anyOf": .array([Wrapped.actionOutputSchema, .object(["type": .string("null")])])])
        }
        fields["type"] = .array([.string(type), .string("null")])
        return .object(fields)
    }
}

/// Marks `Optional` so encoding can tell `String?` from `String` after a dynamic cast.
protocol OptionalOutput {}
extension Optional: OptionalOutput {}

/// A list of one input type, such as `[String]`. Every element must decode, or the list is rejected.
extension Array: ActionInput where Element: ActionInput {
    public static var actionInputSchema: ErgonSchema { .array(of: Element.actionInputSchema) }
    public static func decodeActionInput(_ value: JSONValue) -> Self? {
        guard case .array(let items) = value else { return nil }
        var decoded: [Element] = []
        for item in items {
            guard let element = Element.decodeActionInput(item) else { return nil }
            decoded.append(element)
        }
        return decoded
    }
}

/// One property of an object result. Build fields with ``required(_:_:)``
/// and ``optional(_:_:)`` so every schema comes from an ``ActionOutput`` type.
public struct OutputField: Sendable, Equatable {
    /// The encoded key. With custom `CodingKeys`, use the coded name.
    public let name: String
    /// The JSON Schema of the field's value.
    public let schema: JSONValue
    /// Optional fields may be missing or `null`. `JSONEncoder` omits `nil`.
    public let isOptional: Bool

    /// A field that is always present.
    public static func required<T: ActionOutput>(_ name: String, _ type: T.Type) -> Self {
        Self(name: name, schema: type.actionOutputSchema, isOptional: false)
    }

    /// A field that may be missing or `null`.
    public static func optional<T: ActionOutput>(_ name: String, _ type: T.Type) -> Self {
        Self(name: name, schema: nullable(type.actionOutputSchema), isOptional: true)
    }

    // JSON Schema 2020-12 accepts a list of types, so a nullable string is
    // {"type": ["string", "null"]} and keeps every other keyword.
    static func nullable(_ schema: JSONValue) -> JSONValue {
        guard case .object(var fields) = schema, let type = fields["type"]?.stringValue else { return schema }
        fields["type"] = .array([.string(type), .string("null")])
        return .object(fields)
    }
}

/// An `Encodable` struct returned as a JSON object.
///
/// List the fields once; the schema is derived from them. The fields must
/// match what the type encodes. The MCP server checks every result against
/// the schema and reports a mismatch as a tool error instead of returning it.
///
/// ```swift
/// struct Clip: ActionOutputObject {
///     let text: String
///     let pinned: Bool
///     let app: String?
///     static let actionOutputFields: [OutputField] = [
///         .required("text", String.self), .required("pinned", Bool.self), .optional("app", String.self),
///     ]
/// }
/// ```
public protocol ActionOutputObject: ActionOutput {
    /// The fields of the encoded object, by their coded names.
    static var actionOutputFields: [OutputField] { get }
}

extension ActionOutputObject {
    /// An object schema made from ``actionOutputFields``. You do not write this yourself.
    public static var actionOutputSchema: JSONValue {
        let fields = actionOutputFields
        return .object([
            "type": .string("object"),
            "properties": .object(Dictionary(fields.map { ($0.name, $0.schema) }, uniquingKeysWith: { first, _ in first })),
            "required": .array(fields.filter { !$0.isOptional }.map { .string($0.name) }),
            "additionalProperties": .bool(false),
        ])
    }
}

extension DynamicTool {
    /// Register a pure Swift read. The closure runs without confirmation.
    public static func read<Output: ActionOutput>(
        _ name: String, description: String, run: @escaping @Sendable () async throws -> Output
    ) -> Self {
        action(name, description, [], decode: { _ in () }, run: { _ in try await run() })
    }

    /// A read with one argument, named `argument` in the schema.
    public static func read<Input: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, argument: String,
        run: @escaping @Sendable (Input) async throws -> Output
    ) -> Self {
        action(name, description, [field(argument, Input.self)], decode: { try $0.value(argument) }, run: run)
    }

    /// A read with two arguments, named by `arguments` in that order.
    public static func read<A: ActionInput, B: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, arguments: (String, String),
        run: @escaping @Sendable (A, B) async throws -> Output
    ) -> Self {
        action(
            name, description, [field(arguments.0, A.self), field(arguments.1, B.self)],
            decode: { try ($0.value(arguments.0), $0.value(arguments.1)) },
            run: { try await run($0.0, $0.1) })
    }

    /// The preview is pure. Only approval can run the handler, which must throw only if no effect occurred.
    public static func approvalRequired<Output: ActionOutput>(
        _ name: String, description: String, preview: @escaping @Sendable () -> ActionPreview,
        run: @escaping @Sendable () async throws -> Output
    ) -> Self {
        action(name, description, [], decode: { _ in () }, preview: { _ in preview() }, run: { _ in try await run() })
    }

    /// A write with one argument. The preview is pure; the handler runs only after approval and
    /// must throw only if nothing was changed.
    public static func approvalRequired<Input: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview,
        run: @escaping @Sendable (Input) async throws -> Output
    ) -> Self {
        action(
            name, description, [field(argument, Input.self)], decode: { try $0.value(argument) },
            preview: preview, run: run)
    }

    /// A write with two arguments. The preview is pure; the handler runs only after approval and
    /// must throw only if nothing was changed.
    public static func approvalRequired<A: ActionInput, B: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, arguments: (String, String),
        preview: @escaping @Sendable (A, B) -> ActionPreview,
        run: @escaping @Sendable (A, B) async throws -> Output
    ) -> Self {
        action(
            name, description, [field(arguments.0, A.self), field(arguments.1, B.self)],
            decode: { try ($0.value(arguments.0), $0.value(arguments.1)) },
            preview: { preview($0.0, $0.1) }, run: { try await run($0.0, $0.1) })
    }

    private static func field<T: ActionInput>(_ name: String, _ type: T.Type) -> SchemaProperty {
        SchemaProperty(name: name, description: name, schema: type.actionInputSchema)
    }

    private static func action<Input: Sendable, Output: ActionOutput>(
        _ name: String, _ description: String, _ fields: [SchemaProperty],
        decode: @escaping @Sendable (ToolArguments) throws -> Input,
        preview: (@Sendable (Input) -> ActionPreview)? = nil,
        run: @escaping @Sendable (Input) async throws -> Output
    ) -> Self {
        Self(
            name: name, description: description, arguments: fields,
            effect: preview == nil ? .read : .irreversible, outputSchema: Output.actionOutputSchema
        ) { arguments in
            guard arguments.fields.count == fields.count else { throw ErgonError.generation("Unexpected arguments.") }
            let input = try decode(arguments)
            return Call(
                preview: { preview?(input) ?? ActionPreview(title: name, detail: arguments.jsonString) },
                execute: {
                    let output = try await run(input)
                    if !(Output.self is OptionalOutput.Type), let text = output as? String { return text }
                    do {
                        return try ActionCoding.text(output)
                    } catch {
                        // The approved handler has already succeeded. A failed receipt would allow a retry.
                        if preview != nil { return "Action completed. Result encoding failed." }
                        throw ErgonError.generation("Result encoding failed.")
                    }
                })
        }
    }
}

extension ToolArguments {
    fileprivate func value<T: ActionInput>(_ name: String) throws -> T {
        guard let field = self[name], let value = T.decodeActionInput(field) else {
            throw ErgonError.generation("Invalid or missing argument: \(name).")
        }
        return value
    }
}
