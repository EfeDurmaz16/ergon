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

    /// One line for a log or an error message: the code and what the app or the catalog said.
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
    /// The app is closed and this call needs it open.
    case appNotRunning
    /// The arguments do not match the schema, or the app's own check refused them.
    case inputRejected
    /// The user said no, or the client went away while the prompt was open.
    case denied
    /// Nobody answered the prompt in time.
    case approvalTimeout
    /// Approved in the app, but Touch ID or the password did not succeed.
    case strongAuthFailed
    /// The same write already ran. `details` has `windowSeconds` when a time window applies.
    case duplicate
    /// An earlier run of the same write never recorded how it ended. Check the app before trying again.
    case unresolved
    /// Too many other writes are waiting for a decision. Try again after they are decided.
    case writePending
    /// The client closed its input before the write started.
    case clientClosed
    /// Approved, but the app's state changed meanwhile. Nothing was written.
    case contextChanged
    /// The tool ran and failed. By contract it changed nothing.
    case toolFailed
    /// The outcome could not be recorded or read back. Check the app before trying again.
    case unverified
    /// The user turned AI access to this app off in its settings.
    case accessOff
    /// The user paused AI access to the app. Tools stay listed; calls fail until resumed.
    case paused
    /// Too many calls in a short time. `details` has `retryAfterSeconds`.
    case rateLimited
    /// The tool is not registered, or not allowed for this client.
    case unknownTool
    /// The catalog tried to open the app and could not.
    case launchFailed
    /// The catalog opened the app and it was not ready in time.
    case launchTimeout
    /// The app's server did not answer or exited. For a write, check the app: it may have run.
    case appUnreachable
    /// The registered executable is gone: the app was moved or deleted.
    case appMissing
    /// This client's grant is for another command: the app moved, or another copy registered.
    case commandChanged
    /// The tool was allowed as a read and is now a write, or the reverse.
    case effectChanged
    /// The catalog's allowlist is damaged or has another format, so nothing is served.
    case allowlistUnreadable
    /// A resource address this client cannot reach.
    case unknownResource
    /// This client's grant for the app is paused. The app is not started.
    case appPaused
    /// `unknown_app`: `ergon_activate` named an app this client may not use.
    case unknownApp
    /// A code this version does not know, kept as it was sent.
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

    /// The code for a string as it is sent, such as `app_not_running`.
    public init(_ raw: String) { self = Self.known[raw] ?? .unknown(raw) }

    /// The code as it is sent, such as `app_not_running`.
    public var rawValue: String {
        if case .unknown(let raw) = self { return raw }
        return Self.known.first { $0.value == self }!.key
    }
}
