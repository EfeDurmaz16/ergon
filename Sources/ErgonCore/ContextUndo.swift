import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(CoreData)
import CoreData
#endif
#if canImport(SwiftData)
import SwiftData
#endif

// A live write should be one step on the app's own undo stack, with a name the user can read in
// the Edit menu. And when it is not, the person pressing Approve should know before they press.

extension DynamicTool {
    /// The same write, as a named step on the undo stack of the object it runs on.
    ///
    /// `receiver` finds the object on the main thread, like ``pinnedToReceiver(_:)``. Ergon does
    /// not register the undo itself: your action does, the way it does for a menu command. This
    /// adds the two things around it:
    ///
    /// - After the run, a step the action left without a name gets `actionName`, so the Edit menu
    ///   says "Undo Uppercase Selection" and not just "Undo". A name the app set itself is kept.
    /// - Before the run, the approval prompt gets one line: that the write can be undone, that it
    ///   cannot, or that Ergon does not know yet. See ``ErgonUndoStep/note(for:tool:actionName:)``.
    ///
    /// Put it before `pinned`, so the step is measured around the run the pin let through.
    /// Generated bindings add it to every write bound with `--receiver`. A read is unchanged.
    public func registersUndo(as actionName: String, on receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool {
        guard effect != .read else { return self }
        let name = self.name
        let prepare = self.prepare
        return DynamicTool(
            copying: self, arguments: arguments,
            prepare: { arguments in
                let call = try prepare(arguments)
                var wrapped = Call(
                    preview: {
                        var preview = call.preview()
                        guard Thread.isMainThread else { return preview }
                        let note = MainActor.assumeIsolated {
                            ErgonUndoStep.note(for: try? receiver(), tool: name, actionName: actionName)
                        }
                        preview.detail = preview.detail.isEmpty ? note : preview.detail + "\n\n" + note
                        return preview
                    },
                    execute: {
                        let step = await MainActor.run { ErgonUndoStep(actionName, tool: name, on: try? receiver()) }
                        let output = try await call.execute()
                        await MainActor.run { step.finish() }
                        return output
                    })
                wrapped.idempotencyScope = call.idempotencyScope
                return wrapped
            },
            check: check)
    }
}

/// The undo manager of the store a record lives in: a Core Data object's context, or a SwiftData
/// model's. Nil when the app gave its context none, which is the default for both.
@MainActor
private func storeUndoManager(for object: Any?) -> UndoManager? {
    #if canImport(CoreData)
    if let record = object as? NSManagedObject { return record.managedObjectContext?.undoManager }
    #endif
    #if canImport(SwiftData)
    if #available(macOS 14, iOS 17, *), let record = object as? any PersistentModel {
        return record.modelContext?.undoManager
    }
    #endif
    return nil
}

/// One write, watched for what it leaves on an undo stack.
@MainActor
public final class ErgonUndoStep {
    /// What a finished write left behind.
    public enum Outcome: Sendable, Equatable {
        /// The action registered an undo. The user can take the write back from the Edit menu.
        case registered
        /// Nothing was registered: the write cannot be undone.
        case nothing
    }

    private let actionName: String
    private let tool: String
    private let manager: UndoManager?
    private let couldUndo: Bool
    private let level: Int
    private var opened = 0
    private var observer: (any NSObjectProtocol)?

    /// Starts watching the undo manager of `object`. Call ``finish()`` after the write.
    public init(_ actionName: String, tool: String, on object: Any?) {
        self.actionName = actionName
        self.tool = tool
        manager = Self.undoManager(for: object)
        couldUndo = manager?.canUndo ?? false
        level = manager?.groupingLevel ?? 0
        guard let manager else { return }
        // With the run loop's own grouping, the first registration of a pass opens a group.
        // The step is named here, while its group is open, and not after the write: an async
        // write returns over several passes of the run loop, and the group can be closed by then.
        // A name set with no group open would land on a new, empty step above the real one. The
        // app's own `setActionName` comes after its registration, so it still wins.
        observer = NotificationCenter.default.addObserver(forName: .NSUndoManagerDidOpenUndoGroup, object: manager, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.opened += 1
                if self.opened == 1, self.level == 0 { self.manager?.setActionName(self.actionName) }
            }
        }
    }

    /// Names the step if the action left one without a name, and remembers whether it left one.
    @discardableResult
    public func finish() -> Outcome? {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let manager else {
            Self.outcomes[tool] = .nothing
            return .nothing
        }
        let outcome: Outcome?
        if opened > 0 || (!couldUndo && manager.canUndo) {
            outcome = .registered
        } else if level == 0 {
            outcome = .nothing
        } else {
            // A group was already open, so a registration into it made no sound. Not known.
            outcome = nil
        }
        if outcome == .registered, manager.groupingLevel > 0, manager.undoActionName.isEmpty { manager.setActionName(actionName) }
        if let outcome { Self.outcomes[tool] = outcome }
        // The app's own name wins, and the next prompt should say what the menu will.
        if outcome == .registered { Self.names[tool] = manager.undoActionName }
        return outcome
    }

    /// What the last run of each tool left, in this launch.
    private static var outcomes: [String: Outcome] = [:]

    /// Forgets what earlier runs left. For tests.
    package static func forget() {
        outcomes = [:]
        names = [:]
    }

    /// The name the last run's step has in the Edit menu.
    private static var names: [String: String] = [:]

    /// The line for the approval prompt.
    ///
    /// | Known | Line |
    /// |---|---|
    /// | The object has no undo manager, or the last run left nothing to undo | "This cannot be undone." |
    /// | The last run left an undo step, or the object is a text view with undo on | "Can be undone: Edit > Undo ..." |
    /// | First run on anything else | "It may not be possible to undo this." |
    public static func note(for object: Any?, tool: String, actionName: String) -> String {
        guard undoManager(for: object) != nil else { return "This cannot be undone." }
        switch outcomes[tool] {
        case .registered: return "Can be undone: Edit > Undo \(names[tool] ?? actionName)."
        case .nothing: return "This cannot be undone. The last time it ran, it left nothing to undo."
        case nil: return editsTextWithUndo(object) ? "Can be undone: Edit > Undo \(actionName)." : "It may not be possible to undo this."
        }
    }

    #if canImport(AppKit)
    /// The undo manager a change to `object` would be registered with, or nil when there is none:
    /// no window shows it, or it is a text view with undo turned off.
    public static func undoManager(for object: Any?) -> UndoManager? {
        guard let object else { return nil }
        switch object {
        case let document as NSDocument: return document.hasUndoManager ? document.undoManager : nil
        case let text as NSTextView: return text.allowsUndo ? text.undoManager : nil
        case let responder as NSResponder: return responder.undoManager
        default: return ErgonLiveObject.window(showing: object as AnyObject)?.undoManager ?? storeUndoManager(for: object)
        }
    }

    private static func editsTextWithUndo(_ object: Any?) -> Bool {
        (object as? NSTextView)?.allowsUndo == true
    }
    #else
    public static func undoManager(for object: Any?) -> UndoManager? { storeUndoManager(for: object) }
    private static func editsTextWithUndo(_ object: Any?) -> Bool { false }
    #endif
}
