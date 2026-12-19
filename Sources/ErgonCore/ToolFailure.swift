import AppIntents
import Foundation
import os

/// What a client is told when the app's own code throws: one sentence and a stable code.
///
/// A generated binding passes every error its call throws through ``ToolFailure/report(_:)``.
/// Errors written for people keep their sentence, and well-known system errors get a fixed one.
/// Everything else stays as it was and reaches the client as "Tool call failed." with the code
/// `tool_failed`, so an app's internal error text is not sent by accident.
public struct ToolFailure: ToolRefusal, Equatable {
    /// A short stable word for programs, in lower case with underscores, such as `project_not_found`.
    public let code: String
    /// One sentence for the client to show. It must not name paths or other private details.
    public let reason: String

    /// A failure with your own code and sentence. Throw it from an action to tell the client
    /// exactly this.
    public init(code: String, reason: String) {
        self.code = code
        self.reason = reason
    }

    /// The error to throw in place of `error`. Returns `error` itself when it already says
    /// what to tell the client, or when nothing safe is known about it.
    ///
    /// - A ``ToolRefusal``, an ``ErgonError`` and a cancellation pass through untouched.
    /// - `CocoaError` and `URLError`: a fixed sentence for the common codes, such as
    ///   `file_not_found` or `offline`. The system's own text is not used, because it names paths.
    /// - `LocalizedError` with an `errorDescription`, and App Intents errors that carry a
    ///   localized message: that sentence, which the developer wrote for the user to read.
    /// - An enum error: the case name as the code, `projectNotFound` to `project_not_found`.
    ///   Associated values are never sent.
    public static func report(_ error: any Error) -> any Error {
        if error is any ToolRefusal || error is ErgonError || error is CancellationError { return error }
        if let known = system(error) { return known }
        let code = caseCode(error)
        if !sendsErrorDescriptions {
            // Codes only: the app's own sentences stay in the app.
        } else if let sentence = (error as? any LocalizedError)?.errorDescription.flatMap(clean) {
            return ToolFailure(code: code ?? fallbackCode, reason: sentence)
        }
        if sendsErrorDescriptions, let resource = (error as? any CustomLocalizedStringResourceConvertible)?.localizedStringResource,
           let sentence = clean(String(localized: resource)) {
            return ToolFailure(code: code ?? fallbackCode, reason: sentence)
        }
        if let code {
            let words = code.hasPrefix("app_") && reserved.contains(String(code.dropFirst(4))) ? String(code.dropFirst(4)) : code
            return ToolFailure(code: code, reason: "The tool failed: \(words.replacingOccurrences(of: "_", with: " ")).")
        }
        return error
    }

    /// The one switch for an app that does not want its own error sentences sent to clients.
    /// Set it to false once at launch, for example in `ErgonSetup.setUp()`. A `LocalizedError`
    /// or App Intents error then gives only its code, with the fixed "The tool failed" text.
    /// Fixed system sentences and case-name codes are not affected. The default is true.
    public static var sendsErrorDescriptions: Bool {
        get { descriptionsSwitch.withLock { $0 } }
        set { descriptionsSwitch.withLock { $0 = newValue } }
    }

    private static let descriptionsSwitch = OSAllocatedUnfairLock(initialState: true)

    /// The code of an error nothing more is known about, the same one the server uses.
    public static let fallbackCode = "tool_failed"

    /// Codes the runtime gives its own meaning to. An app's case with the same name gets `app_` in front.
    static let reserved: Set<String> = [
        "app_not_running", "input_rejected", "denied", "approval_timeout", "strong_auth_failed", "duplicate", "unresolved",
        "write_pending", "client_closed", "context_changed", "tool_failed", "unverified", "access_off", "paused", "rate_limited",
    ]

    // MARK: Shapes

    private static func system(_ error: any Error) -> ToolFailure? {
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileNoSuchFile, .fileReadNoSuchFile: return ToolFailure(code: "file_not_found", reason: "The file does not exist.")
            case .fileReadNoPermission, .fileWriteNoPermission:
                return ToolFailure(code: "permission_denied", reason: "The app is not allowed to use that file.")
            case .fileWriteFileExists: return ToolFailure(code: "file_exists", reason: "A file with that name already exists.")
            case .fileWriteOutOfSpace: return ToolFailure(code: "out_of_space", reason: "The disk is full.")
            case .fileWriteVolumeReadOnly: return ToolFailure(code: "read_only", reason: "The disk cannot be written to.")
            case .fileReadCorruptFile, .fileReadUnknownStringEncoding, .fileReadInapplicableStringEncoding:
                return ToolFailure(code: "unreadable_file", reason: "The file could not be read in the expected format.")
            case .fileReadTooLarge: return ToolFailure(code: "file_too_large", reason: "The file is too large.")
            case .fileReadInvalidFileName, .fileWriteInvalidFileName:
                return ToolFailure(code: "invalid_file_name", reason: "The file name is not valid.")
            case .userCancelled: return ToolFailure(code: "cancelled", reason: "The action was cancelled in the app.")
            default: return nil
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return ToolFailure(code: "offline", reason: "The Mac is not connected to the internet.")
            case .timedOut: return ToolFailure(code: "timeout", reason: "The server did not answer in time.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return ToolFailure(code: "server_unreachable", reason: "The server could not be reached.")
            case .userAuthenticationRequired, .userCancelledAuthentication:
                return ToolFailure(code: "sign_in_required", reason: "The app has to be signed in first.")
            case .cancelled: return ToolFailure(code: "cancelled", reason: "The request was cancelled.")
            default: return nil
            }
        }
        return nil
    }

    /// The case of an enum error as a code. nil for anything that is not an enum, and for a
    /// case whose name cannot be read as a plain identifier.
    static func caseCode(_ error: any Error) -> String? {
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return nil }
        // A case with a payload shows its name as the child's label; a plain case only when printed.
        let printed = String(describing: error)
        let name = mirror.children.first?.label ?? String(printed.prefix { $0 != "(" })
        guard name.wholeMatch(of: /[A-Za-z][A-Za-z0-9]{0,62}/) != nil else { return nil }
        let code = snakeCase(name)
        return reserved.contains(code) ? "app_" + code : code
    }

    /// `projectNotFound` to `project_not_found`, `invalidURL` to `invalid_url`.
    static func snakeCase(_ name: String) -> String {
        let letters = Array(name)
        var out = ""
        for (index, letter) in letters.enumerated() {
            if letter.isUppercase, index > 0 {
                let previous = letters[index - 1]
                let next = index + 1 < letters.count ? letters[index + 1] : nil
                if previous.isLowercase || previous.isNumber || (previous.isUppercase && next?.isLowercase == true) { out.append("_") }
            }
            out.append(contentsOf: letter.lowercased())
        }
        return String(out.prefix(64))
    }

    /// One line of at most 300 characters, or nil when there is nothing to say.
    private static func clean(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? nil : String(line.prefix(300))
    }
}
