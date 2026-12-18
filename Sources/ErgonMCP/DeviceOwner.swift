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
    ///
    /// Inside a test run it denies without asking, unless `ERGON_UI_TESTS=1`: a test must never put
    /// a system prompt on the developer's screen by accident. Tests pass their own check.
    public static let localAuthentication = DeviceOwnerCheck { reason in
        #if canImport(LocalAuthentication)
        if isTestRun, ProcessInfo.processInfo.environment["ERGON_UI_TESTS"] != "1" { return false }
        let context = LAContext()
        var error: NSError?
        guard !Task.isCancelled, context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
<<<<<<< HEAD
        // LAContext is not Sendable on every SDK; invalidate is documented as safe from any thread.
        nonisolated(unsafe) let shared = context
        return await withTaskCancellationHandler {
            (try? await shared.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        } onCancel: {
            shared.invalidate()
=======
        // LAContext is not Sendable in every SDK. invalidate() is documented as safe to call from
        // another thread while an evaluation is in flight, which is all the handler does.
        let held = Held(context)
        return await withTaskCancellationHandler {
            (try? await held.context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        } onCancel: {
            held.context.invalidate()
>>>>>>> 5a067e14d97a3b554dab8f39e499a7ec58625e84
        }
        #else
        return false
        #endif
    }

    /// True under XCTest or Swift Testing.
    static var isTestRun: Bool {
        NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.processName.hasSuffix("PackageTests") || ProcessInfo.processInfo.processName == "xctest"
            || ProcessInfo.processInfo.processName == "swiftpm-testing-helper"
    }

    /// Denies every write that needs it.
    public static let unavailable = DeviceOwnerCheck { _ in false }
}
