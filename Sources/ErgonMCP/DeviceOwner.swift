import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Proof that the device owner is present, asked after the host approves a write whose tool
/// requires ``DynamicTool/ApprovalPolicy/deviceOwner``.
///
/// The default asks LocalAuthentication for `.deviceOwnerAuthentication`: Touch ID, or the
/// account password. The system draws that prompt, so a process that presses buttons through
/// Accessibility cannot answer it. Anything that is not a clear yes is a no.
public struct DeviceOwnerCheck: Sendable {
    let confirm: @MainActor @Sendable (_ reason: String) async -> Bool

    /// A custom check, for example in tests. Return true only when the owner proved presence.
    public init(_ confirm: @escaping @MainActor @Sendable (_ reason: String) async -> Bool) {
        self.confirm = confirm
    }

    /// Touch ID with password fallback. Denies when the device has neither, and when the task is
    /// cancelled, for example because the client disconnected.
    public static let localAuthentication = DeviceOwnerCheck { reason in
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var error: NSError?
        guard !Task.isCancelled, context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return await withTaskCancellationHandler {
            (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        } onCancel: {
            context.invalidate()
        }
        #else
        return false
        #endif
    }

    /// Denies every write that needs it.
    public static let unavailable = DeviceOwnerCheck { _ in false }
}
