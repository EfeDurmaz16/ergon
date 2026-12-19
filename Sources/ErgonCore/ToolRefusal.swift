import Foundation

/// An error a tool or its check throws on purpose: a sentence for the client and a stable code.
///
/// The runtime hands both to the caller as they are. Any other error is reported without its
/// details, so an app's internal error text does not reach the client. The MCP server puts the
/// code in `_meta["dev.ergon/error"].code`, where a client can branch on it without reading text.
public protocol ToolRefusal: Error, Sendable {
    /// Lowercase letters, digits and underscores, at most 64, such as `input_rejected`.
    /// Anything else is reported as `input_rejected`.
    var code: String { get }
    /// One sentence the client may show.
    var reason: String { get }
}

extension InputRejected: ToolRefusal {
    /// The code a client gets: `input_rejected`.
    public var code: String { "input_rejected" }
}

extension ToolRefusal {
    /// The code if it is well formed, else `input_rejected`.
    package var safeCode: String {
        code.wholeMatch(of: /[a-z0-9_]{1,64}/) == nil ? "input_rejected" : code
    }
}
