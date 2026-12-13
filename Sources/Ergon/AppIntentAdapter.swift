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

    private static func check<I: AppIntent>(_ type: I.Type) throws {
        guard type.authenticationPolicy == .alwaysAllowed, type.supportedModes == .background else {
            throw ErgonError.generation("Only background intents without system authentication can run directly.")
        }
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
        guard let result = try await intent.perform().value ?? missingValue else {
            throw ErgonError.generation("The intent returned no value.")
        }
        return result
    }
}
