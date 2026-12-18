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
    /// The app's own check of the arguments against its current state. Runs before a read and
    /// before a write is staged, and again right before an approved write runs.
    package let check: (@Sendable (ActionInputs) async throws -> Void)?
    /// App conformances the binding asks for, and whether the app has each one.
    public private(set) var hooks: [AppHook] = []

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
        self.check = nil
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
        self.check = nil
    }

    package init(copying tool: DynamicTool, arguments: [SchemaProperty], prepare: @escaping @Sendable (ToolArguments) throws -> Call,
                 check: (@Sendable (ActionInputs) async throws -> Void)?) {
        name = tool.name
        description = tool.description
        self.arguments = arguments
        effect = tool.effect
        outputSchema = tool.outputSchema
        self.prepare = prepare
        undoRun = tool.undoRun
        self.check = check
        hooks = tool.hooks
    }

    /// The same tool, recording that its binding asks the app for `name`, such as
    /// `ErgonCheckLogTime`, and whether the app conforms. `mcp --check` reports a missing one.
    public func hook(_ kind: AppHook.Kind, _ name: String, found: Bool) -> DynamicTool {
        var copy = self
        copy.hooks.append(AppHook(kind: kind, name: name, found: found))
        return copy
    }

    /// The same tool with a check that depends on app state, such as an index that must be
    /// within the current item count. Throw ``InputRejected`` with a sentence for the client;
    /// any other error is reported without its details. Nothing else of the tool runs then.
    /// A second `checked` runs after the first.
    public func checked(_ check: @escaping @Sendable (ActionInputs) async throws -> Void) -> DynamicTool {
        let previous = self.check
        return DynamicTool(copying: self, arguments: arguments, prepare: prepare) { inputs in
            try await previous?(inputs)
            try await check(inputs)
        }
    }

    /// The same tool with static limits on named arguments, advertised in its schema and checked
    /// before anything else of the tool runs. Throws if a name is not one of its arguments.
    public func limited(_ limits: [String: InputLimits]) throws -> DynamicTool {
        let known = Set(arguments.map(\.name))
        if let unknown = limits.keys.sorted().first(where: { !known.contains($0) }) {
            throw ErgonError.generation("\(name) has no argument named \(unknown).")
        }
        let fields = arguments.map { field in limits[field.name].map(field.limited) ?? field }
        let schema = ErgonSchema.object(name: name, properties: fields).jsonSchema
        let prepare = self.prepare
        return DynamicTool(copying: self, arguments: fields, prepare: { arguments in
            if let problem = InputValidation.violation(arguments.fields.filter { $0.value != .null }, schema: schema) {
                throw InputRejected(problem)
            }
            return try prepare(arguments)
        }, check: check)
    }

    /// The argument shape as one object schema, which is what a model backend
    /// needs to constrain generation.
    public var schema: ErgonSchema {
        .object(name: name, properties: arguments)
    }
}

/// Thrown by an input check to refuse a call. `reason` becomes the tool error the client sees,
/// so write it as one plain sentence that says what to change, without private data.
public struct InputRejected: Error, Sendable, Equatable, CustomStringConvertible {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String { reason }
}

/// An app conformance a generated binding asks for: a check that runs before the app's code, a
/// preview that writes the approval prompt, or a receiver that finds the object to act on.
public struct AppHook: Sendable, Equatable {
    public enum Kind: String, Sendable { case check, preview, receiver }
    public let kind: Kind
    /// The protocol name, such as `ErgonCheckLogTime`.
    public let name: String
    public let found: Bool

    public init(kind: Kind, name: String, found: Bool) {
        self.kind = kind
        self.name = name
        self.found = found
    }
}
