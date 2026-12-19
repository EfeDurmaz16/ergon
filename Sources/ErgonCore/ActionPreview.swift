import Foundation

/// What the approval sheet shows for a staged call.
public struct ActionPreview: Sendable, Equatable, Codable {
    /// Short imperative headline, e.g. "Create calendar event".
    public var title: String
    /// The specifics, e.g. "Dis randevusu, Fri Jul 25, 09:00-10:00".
    public var detail: String

    /// A preview with this headline and these specifics.
    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}
