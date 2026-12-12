import Foundation

/// A result whose JSON representation can be described before running the action.
public protocol ActionOutput: Encodable, Sendable {
    static var actionOutputSchema: JSONValue { get }
}

/// One required field. Decoding must be pure and reject values outside the advertised schema.
public protocol ActionInput: ActionOutput {
    static var actionInputSchema: ErgonSchema { get }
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

extension Array: ActionOutput where Element: ActionOutput {
    public static var actionOutputSchema: JSONValue {
        .object(["type": .string("array"), "items": Element.actionOutputSchema])
    }
}

extension DynamicTool {
    /// Register a pure Swift read. The closure runs without confirmation.
    public static func read<Output: ActionOutput>(
        _ name: String, description: String, run: @escaping @Sendable () async throws -> Output
    ) -> Self {
        action(name, description, [], decode: { _ in () }, run: { _ in try await run() })
    }

    public static func read<Input: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, argument: String,
        run: @escaping @Sendable (Input) async throws -> Output
    ) -> Self {
        action(name, description, [field(argument, Input.self)], decode: { try $0.value(argument) }, run: run)
    }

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

    public static func approvalRequired<Input: ActionInput, Output: ActionOutput>(
        _ name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview,
        run: @escaping @Sendable (Input) async throws -> Output
    ) -> Self {
        action(
            name, description, [field(argument, Input.self)], decode: { try $0.value(argument) },
            preview: preview, run: run)
    }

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
                    if let text = output as? String { return text }
                    do {
                        let bytes = try JSONEncoder().encode(output)
                        if case .object(let fields) = Output.actionOutputSchema, fields["type"] == .string("string") {
                            return try JSONDecoder().decode(String.self, from: bytes)
                        }
                        return String(decoding: bytes, as: UTF8.self)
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
