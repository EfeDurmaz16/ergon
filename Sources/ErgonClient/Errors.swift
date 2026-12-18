import Foundation

/// Why a call failed.
public enum ErgonClientError: Error, Sendable, Equatable, CustomStringConvertible {
    /// A refusal with a code, from the app or from the catalog. `details` is the whole
    /// `dev.ergon/error` object, such as `windowSeconds` for a duplicate.
    case refused(ErgonErrorCode, message: String, details: JSONValue?)
    /// `isError` with no code. The text says why.
    case failed(message: String)
    /// A JSON-RPC error with no Ergon code.
    case protocolError(code: Int, message: String)
    /// The catalog process could not start, exited, or did not answer in time.
    case transport(String)

    public var description: String {
        switch self {
        case .refused(let code, let message, _): "\(code.rawValue): \(message)"
        case .failed(let message): message
        case .protocolError(let code, let message): "JSON-RPC \(code): \(message)"
        case .transport(let message): message
        }
    }
}

/// The documented codes (docs/mcp.md "What a client can rely on", docs/local-catalog.md
/// "Error codes"). Any other code is `.unknown`, so a new code never breaks a client.
public enum ErgonErrorCode: Sendable, Equatable, Hashable {
    case appNotRunning, inputRejected, denied, approvalTimeout, strongAuthFailed, duplicate, unresolved
    case writePending, clientClosed, contextChanged, toolFailed, unverified, accessOff, paused, rateLimited
    case unknownTool, launchFailed, launchTimeout, appUnreachable
    case appMissing, commandChanged, effectChanged, allowlistUnreadable, unknownResource, appPaused, unknownApp
    case unknown(String)

    private static let known: [String: ErgonErrorCode] = [
        "app_not_running": .appNotRunning, "input_rejected": .inputRejected, "denied": .denied,
        "approval_timeout": .approvalTimeout, "strong_auth_failed": .strongAuthFailed, "duplicate": .duplicate,
        "unresolved": .unresolved, "write_pending": .writePending, "client_closed": .clientClosed,
        "context_changed": .contextChanged, "tool_failed": .toolFailed, "unverified": .unverified,
        "access_off": .accessOff, "paused": .paused, "rate_limited": .rateLimited,
        "unknown_tool": .unknownTool, "launch_failed": .launchFailed, "launch_timeout": .launchTimeout,
        "app_unreachable": .appUnreachable, "app_missing": .appMissing, "command_changed": .commandChanged,
        "effect_changed": .effectChanged, "allowlist_unreadable": .allowlistUnreadable, "app_paused": .appPaused, "unknown_app": .unknownApp,
        "unknown_resource": .unknownResource,
    ]

    public init(_ raw: String) { self = Self.known[raw] ?? .unknown(raw) }

    public var rawValue: String {
        if case .unknown(let raw) = self { return raw }
        return Self.known.first { $0.value == self }!.key
    }
}
