import Foundation

/// What one read returned, for writing an `--expect` value.
public struct CallResult: Sendable {
    /// `structuredContent.value`, or the single text item when the server has no output schema.
    public var value: JSON?
    /// `structuredContent` or `text`.
    public var source: String?
    public var failure: VerifyFailure?
    public var warnings: [String]
}

/// Calls one read tool once over stdio, the way `verifyDirect` does (isolated home, read-only
/// check), and returns what it gave back instead of comparing it. Writes are refused.
public func callDirect(
    command: [String], tool: String, arguments: JSON = .object([:]), timeout: Duration = .seconds(30),
    live: Bool = false, liveCheck: (@Sendable () -> Bool)? = nil
) async throws -> CallResult {
    // A string no tool returns, so the comparison always fails and `actual` carries the value.
    // A string keeps the text fallback available for servers without an output schema.
    let sentinel = JSON.string("ergon call " + UUID().uuidString)
    let results = try await verifyDirect(
        command: command, cases: [VerifyCase(tool: tool, arguments: arguments, expected: sentinel)], timeout: timeout,
        live: live, liveCheck: liveCheck)
    guard let result = results.first else {
        return CallResult(failure: VerifyFailure(.protocolError, "No result."), warnings: [])
    }
    var failure = result.failure
    if let kind = failure?.kind, kind == .wrongType || kind == .wrongValue { failure = nil }
    if result.verified, result.actual == sentinel { failure = VerifyFailure(.protocolError, "The tool echoed the probe.") }
    return CallResult(
        value: failure == nil ? result.actual : nil, source: result.actualSource, failure: failure,
        warnings: result.warnings)
}
