import AppIntents

/// Exposes reviewed app-owned intents as tools. Direct calls to perform() have no
/// system parameter resolution, authentication, donation, or presentation context.
/// Only adapt self-contained, background-safe intents. Bind every required input.
public enum AppIntentAdapter {
    /// Register a read with no required parameters and an explicit host policy.
    public static func read<I: AppIntent>(
        _ type: I.Type, name: String, description: String,
        authorize: @escaping @Sendable () async -> Bool
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue, I.PerformResult.Value: ActionOutput {
        try check(type)
        return .read(name, description: description) {
            try await perform(type, authorized: await authorize()) { _ in }
        }
    }

    /// Bind a single typed input to a fresh intent after checking access.
    public static func read<I: AppIntent, Input: ActionInput>(
        _ type: I.Type, name: String, description: String, argument: String,
        authorize: @escaping @Sendable (Input) async -> Bool,
        bind: @escaping @Sendable (inout I, Input) throws -> Void
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue, I.PerformResult.Value: ActionOutput {
        try check(type)
        return .read(name, description: description, argument: argument) { (input: Input) in
            try await perform(type, authorized: await authorize(input)) { try bind(&$0, input) }
        }
    }

    /// Stage the action first. Check current host policy after approval, before binding.
    /// A thrown error must mean no effect occurred. Use only reliable local writes.
    public static func approvalRequired<I: AppIntent, Input: ActionInput>(
        _ type: I.Type, name: String, description: String, argument: String,
        preview: @escaping @Sendable (Input) -> ActionPreview,
        authorize: @escaping @Sendable (Input) async -> Bool,
        bind: @escaping @Sendable (inout I, Input) throws -> Void
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue<String> {
        try check(type)
        return .approvalRequired(name, description: description, argument: argument, preview: preview) { input in
            // A normal return may have committed the write even if the intent supplied no message.
            try await perform(
                type, authorized: await authorize(input), missingValue: "Intent completed without a result."
            ) {
                try bind(&$0, input)
            }
        }
    }

    /// Register a read whose result is not an ``ActionOutput``, such as an
    /// `AppEntity`. `map` picks the fields to publish; the entity type is not
    /// conformed or changed. `map` must be pure: it runs after `perform()`.
    public static func read<I: AppIntent, Output: ActionOutput>(
        _ type: I.Type, name: String, description: String,
        authorize: @escaping @Sendable () async -> Bool,
        map: @escaping @Sendable (I.PerformResult.Value) throws -> Output
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue {
        try check(type)
        return .read(name, description: description) {
            try map(try await perform(type, authorized: await authorize()) { _ in })
        }
    }

    /// A single bound input and a mapped result. See ``read(_:name:description:authorize:map:)``.
    public static func read<I: AppIntent, Input: ActionInput, Output: ActionOutput>(
        _ type: I.Type, name: String, description: String, argument: String,
        authorize: @escaping @Sendable (Input) async -> Bool,
        bind: @escaping @Sendable (inout I, Input) throws -> Void,
        map: @escaping @Sendable (I.PerformResult.Value) throws -> Output
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue {
        try check(type)
        return .read(name, description: description, argument: argument) { (input: Input) in
            try map(try await perform(type, authorized: await authorize(input)) { try bind(&$0, input) })
        }
    }

    /// Stage a write whose intent returns something other than a string.
    ///
    /// `summary` turns the result into the confirmation text and cannot throw:
    /// once `perform()` returned, the write may be committed, and a throw here
    /// would read as "nothing happened". A missing value gets a fixed message.
    public static func approvalRequired<I: AppIntent, Input: ActionInput>(
        _ type: I.Type, name: String, description: String, argument: String,
        preview: @escaping @Sendable (Input) -> ActionPreview,
        authorize: @escaping @Sendable (Input) async -> Bool,
        bind: @escaping @Sendable (inout I, Input) throws -> Void,
        summary: @escaping @Sendable (I.PerformResult.Value) -> String
    ) throws -> DynamicTool where I.PerformResult: ReturnsValue {
        try check(type)
        return .approvalRequired(name, description: description, argument: argument, preview: preview) { input in
            guard await authorize(input), !Task.isCancelled else {
                throw ErgonError.generation("The host did not authorize this intent.")
            }
            try check(type)
            var intent = I()
            try bind(&intent, input)
            do {
                guard let value = try await intent.perform().value else { return "Intent completed without a result." }
                return summary(value)
            } catch {
                throw ToolFailure.report(error)
            }
        }
    }

    /// The entity with this identifier, found through the entity's own `defaultQuery`, which is
    /// how the system resolves an entity parameter. `id` is the text form of the entity's `id`.
    /// Throws ``InputRejected`` when the text is not an identifier or nothing has it.
    ///
    /// When the entity's query is an `EntityStringQuery`, text that is not the id of anything is
    /// searched for, as the system does with what a person types. One match is used. Several
    /// are refused with their ids, never their names, so the client picks one and asks again.
    public static func entity<E: AppEntity>(_ type: E.Type, id: String, argument: String) async throws -> E {
        guard let query = E.defaultQuery as? any EntityStringQuery else {
            guard let found = try await entities(type, ids: [id], argument: argument).first else {
                throw InputRejected("No \(argument) has the id \(id.prefix(80)).")
            }
            return found
        }
        if let identifier = E.ID.entityIdentifier(for: id),
           let found = try await E.defaultQuery.entities(for: [identifier]).first(where: { $0.id == identifier }) {
            return found
        }
        let matches = try await search(query, text: id, as: type)
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw InputRejected("No \(argument) has the id or matches the text \(id.prefix(80)).") }
        // Exactly one whose shown title is the text wins over longer titles that contain it.
        let exact = matches.filter { String(localized: $0.displayRepresentation.title).caseInsensitiveCompare(id) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        let ids = matches.prefix(10).map { identifier(of: $0) }.joined(separator: ", ")
        throw InputRejected("\(matches.count) \(argument) items match that text. Pass the id of one: \(ids)\(matches.count > 10 ? ", ..." : "").")
    }

    private static func search<Q: EntityStringQuery, E: AppEntity>(_ query: Q, text: String, as type: E.Type) async throws -> [E] {
        try await query.entities(matching: text).items.compactMap { $0 as? E }
    }

    /// Checks `value` against what a parameter's options provider offers right now, which is
    /// the list the system shows in its picker. Throws ``InputRejected`` naming the values when
    /// it is not among them. A provider that offers nothing of this type restricts nothing.
    public static func offered<P: DynamicOptionsProvider, Value: Equatable & Sendable>(
        _ value: Value, by provider: P, argument: String
    ) async throws {
        let options = try await provider.results().items.compactMap { $0 as? Value }
        if options.isEmpty || options.contains(value) { return }
        let shown = options.prefix(20).map { String(describing: $0).prefix(60) }.joined(separator: ", ")
        throw InputRejected("\(argument) must be one of the values the app offers: \(shown)\(options.count > 20 ? ", ..." : "").")
    }

    /// The entities with these identifiers, in the order asked for. Every one must exist.
    /// When the entity's query is an `EntityStringQuery`, each item is an id or text to find
    /// one entity by, as in ``entity(_:id:argument:)``.
    public static func entities<E: AppEntity>(_ type: E.Type, ids: [String], argument: String) async throws -> [E] {
        if E.defaultQuery is any EntityStringQuery {
            var found: [E] = []
            for id in ids { found.append(try await entity(type, id: id, argument: argument)) }
            return found
        }
        var identifiers: [E.ID] = []
        for id in ids {
            guard let identifier = E.ID.entityIdentifier(for: id) else {
                throw InputRejected("\(argument) is not a valid id: \(id.prefix(80)).")
            }
            identifiers.append(identifier)
        }
        let found = try await E.defaultQuery.entities(for: identifiers)
        var ordered: [E] = []
        for (identifier, id) in zip(identifiers, ids) {
            guard let match = found.first(where: { $0.id == identifier }) else {
                throw InputRejected("No \(argument) has the id \(id.prefix(80)).")
            }
            ordered.append(match)
        }
        return ordered
    }

    /// The text form of an entity's identifier, which ``entity(_:id:argument:)`` takes back.
    public static func identifier<E: AppEntity>(of entity: E) -> String {
        entity.id.entityIdentifierString
    }

    /// Whether this intent may be run directly: it needs no system authentication and no
    /// foreground app. Generated bindings that set several parameters check this themselves.
    public static func runsDirectly<I: AppIntent>(_ type: I.Type) -> Bool {
        type.authenticationPolicy == .alwaysAllowed && runsInBackground(type)
    }

    private static func check<I: AppIntent>(_ type: I.Type) throws {
        guard type.authenticationPolicy == .alwaysAllowed, runsInBackground(type) else {
            throw ErgonError.generation("Only background intents without system authentication can run directly.")
        }
    }

    // `supportedModes` exists from macOS 26 and iOS 26. Before that the only
    // declaration of foreground use is `openAppWhenRun`, which is what the
    // system itself consulted on those releases.
    private static func runsInBackground<I: AppIntent>(_ type: I.Type) -> Bool {
        if #available(macOS 26.0, iOS 26.0, *) { return type.supportedModes == .background }
        return !type.openAppWhenRun
    }

    private static func perform<I: AppIntent>(
        _ type: I.Type, authorized: Bool, missingValue: I.PerformResult.Value? = nil, bind: (inout I) throws -> Void
    ) async throws -> I.PerformResult.Value {
        guard authorized, !Task.isCancelled else {
            throw ErgonError.generation("The host did not authorize this intent.")
        }
        try check(type)
        var intent = I()
        try bind(&intent)
        do {
            guard let result = try await intent.perform().value ?? missingValue else {
                throw ErgonError.generation("The intent returned no value.")
            }
            return result
        } catch {
            // What the intent itself threw, as a sentence and a code where one is safe to give.
            throw ToolFailure.report(error)
        }
    }
}
