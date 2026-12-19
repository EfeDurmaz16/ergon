import Foundation

/// What a pinned write would act on right now: where, a bounded excerpt, and a reference.
///
/// A client reads this, decides, and passes ``context`` back to the write as its `context`
/// argument. The write then runs on exactly what was read or not at all: if the document, its
/// content or the selection changed in between, the client gets `context_changed` and the user
/// is never asked.
public struct ErgonLiveContext: ActionOutputObject, Equatable {
    /// The name of the write's optional argument that takes ``context``.
    public static let argument = "context"

    /// The document's name, or the window's title.
    public let document: String
    /// What is selected, as text. Cut at ``DynamicTool/liveContext(_:description:limit:of:)``'s limit.
    public let excerpt: String
    /// True when ``excerpt`` is shorter than the selection.
    public let truncated: Bool
    /// Stands for the object, its content and its selection at the time of the read.
    public let context: String

    /// A result with these values. A generated read makes them; an app rarely needs to.
    public init(document: String, excerpt: String, truncated: Bool, context: String) {
        self.document = document
        self.excerpt = excerpt
        self.truncated = truncated
        self.context = context
    }

    public static var actionOutputFields: [OutputField] {
        [.required("document", String.self), .required("excerpt", String.self), .required("truncated", Bool.self), .required("context", String.self)]
    }
}

extension DynamicTool {
    /// A read of what a pinned write would act on. `ergon add --read-context` generates one next
    /// to the write.
    ///
    /// `receiver` finds the object on the main thread, the same way the write's pin does. The
    /// excerpt is what the approval prompt of a pinned write shows: the selected text, or the
    /// text of the selected rows. It is at most `limit` characters.
    public static func liveContext(
        _ name: String, description: String, limit: Int = 2000,
        of receiver: @escaping @MainActor @Sendable () throws -> Any?
    ) -> DynamicTool {
        .read(name, description: description, inputs: []) { @MainActor (_: ActionInputs) async throws -> ErgonLiveContext in
            let object = try receiver()
            guard let token = ErgonContextToken.selection(of: object) else {
                throw InputRejected("\(name) needs a current document or selection, and there is none.")
            }
            // One past the limit, so a selection of exactly `limit` characters is not called cut.
            let shown = ActionPreview.selection(name, of: object, limit: limit + 1).detail
            return ErgonLiveContext(
                document: ErgonLiveObject.name(of: object) ?? "", excerpt: String(shown.prefix(limit)),
                truncated: shown.count > limit, context: token.digest)
        }
        // What is selected exists only in the running app.
        .runningAppOnly()
    }
}
