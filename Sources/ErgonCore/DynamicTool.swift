import Foundation

/// A tool defined by data instead of by a Swift type.
///
/// Hand-written tools stay the right answer for platform APIs: EventKit has no
/// Android equivalent, so nothing is gained by making it a descriptor. Remote
/// services are the opposite. They are identical on every platform, there is
/// an unbounded number of them, and adding one must not require an app
/// release. Those arrive here.
///
/// Effect is declared, not inferred, and it decides everything downstream:
/// whether the call runs during generation, stops to ask, or offers an undo.
public struct DynamicTool: Sendable {
    public enum Effect: Sendable, Equatable {
        /// No side effects. Runs during generation.
        case read
        /// Changes the world and cannot be put back. Stages an approval.
        case irreversible
        /// Changes the world and can be put back, so it runs and offers an
        /// undo rather than interrupting.
        case reversible
    }

    public let name: String
    public let description: String
    public let arguments: [SchemaProperty]
    public let effect: Effect

    /// The schema of a typed Swift action's result, if known.
    public let outputSchema: JSONValue?

    package struct Call: Sendable {
        package let preview: @Sendable () -> ActionPreview
        package let execute: @Sendable () async throws -> String

        package init(preview: @escaping @Sendable () -> ActionPreview, execute: @escaping @Sendable () async throws -> String) {
            self.preview = preview
            self.execute = execute
        }
    }

    // Freeze validated arguments once, before either preview or execution.
    package let prepare: @Sendable (ToolArguments) throws -> Call
    package let undoRun: (@Sendable (ToolArguments) async throws -> String)?

    /// - Parameters:
    ///   - preview: what the approval sheet or the undo bar shows. Defaults to
    ///     the tool name and its arguments, which is honest but not friendly,
    ///     so pass one for anything a user will actually see.
    ///   - undo: required for `.reversible` and ignored otherwise. A tool that
    ///     claims reversibility without one is rejected at construction, since
    ///     the whole point of running unasked is that the undo exists.
    public init(
        name: String,
        description: String,
        arguments: [SchemaProperty],
        effect: Effect,
        preview: (@Sendable (ToolArguments) -> ActionPreview)? = nil,
        run: @escaping @Sendable (ToolArguments) async throws -> String,
        undo: (@Sendable (ToolArguments) async throws -> String)? = nil
    ) {
        precondition(
            effect != .reversible || undo != nil,
            "\(name) declares itself reversible but implements no undo")
        self.name = name
        self.description = description
        self.arguments = arguments
        self.effect = effect
        self.outputSchema = nil
        self.prepare = { args in
            Call(
                preview: { preview?(args) ?? ActionPreview(title: name, detail: args.jsonString) },
                execute: { try await run(args) })
        }
        self.undoRun = undo
    }

    package init(
        name: String, description: String, arguments: [SchemaProperty], effect: Effect,
        outputSchema: JSONValue, prepare: @escaping @Sendable (ToolArguments) throws -> Call
    ) {
        self.name = name
        self.description = description
        self.arguments = arguments
        self.effect = effect
        self.outputSchema = outputSchema
        self.prepare = prepare
        self.undoRun = nil
    }

    /// The argument shape as one object schema, which is what a model backend
    /// needs to constrain generation.
    public var schema: ErgonSchema {
        .object(name: name, properties: arguments)
    }
}
