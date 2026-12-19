import Foundation

/// A staged consequential call, waiting for the user's decision.
/// Nothing behind an Approval has executed yet, and nothing ever will
/// unless `Ergon.approve(_:)` is called with its id.
public struct Approval: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// The natural-language intent this call was resolved from, frozen at
    /// staging time. Receipts use this, not whatever the user typed later.
    public let intent: String
    /// The tool that would run.
    public let toolName: String
    /// What to show the user before they decide.
    public let preview: ActionPreview
    /// Whether the change can be undone after it ran.
    public let isReversible: Bool
    /// The resolved typed arguments, canonical JSON. What you approve is
    /// exactly what executes.
    public let argumentsJSON: String
    /// Derived from (intent, tool, arguments). Re-running a confirmed
    /// intent produces the same key, and a key that already succeeded is
    /// never executed again.
    public let idempotencyKey: String

    package init(
        id: UUID, intent: String, toolName: String, preview: ActionPreview, isReversible: Bool,
        argumentsJSON: String, idempotencyKey: String
    ) {
        self.id = id
        self.intent = intent
        self.toolName = toolName
        self.preview = preview
        self.isReversible = isReversible
        self.argumentsJSON = argumentsJSON
        self.idempotencyKey = idempotencyKey
    }
}
