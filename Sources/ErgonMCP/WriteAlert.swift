#if canImport(AppKit)
import AppKit

/// The app's own approval prompt for a staged write, as an `NSAlert` sheet.
///
/// Pass it as `confirmWrite`. Deny is the default button and Escape denies. Approve has no key
/// equivalent, so only a deliberate click approves. If the task is cancelled, for example because
/// the client disconnected, the sheet closes and the answer is deny.
///
///     confirmWrite: { approval in
///         await WriteAlert.confirm(approval, attachedTo: NSApp.mainWindow)
///     }
public enum WriteAlert {
    /// False in a process that never started AppKit, such as `<App> mcp` with no live socket,
    /// where `NSApp` is nil and reading it traps. Replaceable in tests.
    @MainActor static var applicationIsRunning: () -> Bool = { NSApp != nil }

    @MainActor
    public static func confirm(
        _ approval: Approval, attachedTo window: NSWindow?, requester: String = "An AI client"
    ) async -> Bool {
        // No application, no prompt: deny.
        guard applicationIsRunning() else { return false }
        // An app launched from a terminal may have no key or main window until it is activated.
        let visible = NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil }
        guard !Task.isCancelled, let window = window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? visible else { return false }
        let prompt = Prompt(approval, requester: requester)
        return await withTaskCancellationHandler {
            await prompt.present(on: window)
        } onCancel: {
            Task { @MainActor in prompt.cancel() }
        }
    }

    @MainActor
    final class Prompt {
        /// How long Approve stays disabled after the prompt appears. A click or key press aimed at
        /// the window just before the sheet slid in must not land on Approve.
        static let armDelay: TimeInterval = 0.7

        let alert = NSAlert()
        private weak var window: NSWindow?
        private var monitor: Any?
        private var finished = false

        init(_ approval: Approval, requester: String) {
            alert.alertStyle = .warning
            alert.messageText = PreviewText.visible(approval.preview.title)
            alert.informativeText = "\(requester) asked \(ProcessInfo.processInfo.processName) to do this. "
                + "Nothing changes unless you approve."
            let deny = alert.addButton(withTitle: "Deny")
            deny.keyEquivalent = "\r"
            let approve = alert.addButton(withTitle: "Approve")
            approve.keyEquivalent = ""
            approve.isEnabled = false
            approve.setAccessibilityIdentifier("ergon.approve")
            deny.setAccessibilityIdentifier("ergon.deny")
            alert.accessoryView = Self.detailView(PreviewText.visible(approval.preview.detail))
        }

        func present(on window: NSWindow) async -> Bool {
            self.window = window
            return await withCheckedContinuation { continuation in
                // Escape denies even if focus moved to Approve.
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, event.keyCode == 53, event.window === self.alert.window else { return event }
                    self.cancel()
                    return nil
                }
                alert.beginSheetModal(for: window) { [weak self] response in
                    self?.cleanUp()
                    continuation.resume(returning: response == .alertSecondButtonReturn)
                }
                // Keyboard focus starts on Deny too, so Space cannot approve by accident.
                alert.window.makeFirstResponder(alert.buttons.first)
                NSApp.requestUserAttention(.informationalRequest)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.armDelay) { [weak self] in
                    MainActor.assumeIsolated { self?.arm() }
                }
            }
        }

        /// Let Approve be clicked. Called once the prompt has been on screen for ``armDelay``.
        func arm() {
            guard !finished else { return }
            alert.buttons.first { $0.title == "Approve" }?.isEnabled = true
        }

        func cancel() {
            guard !finished else { return }
            finished = true
            if let window, alert.window.sheetParent != nil {
                window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
            }
        }

        private func cleanUp() {
            finished = true
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private static func detailView(_ detail: String) -> NSView {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                text.string = detail
                text.setAccessibilityIdentifier("ergon.preview")
            }
            return scroll
        }
    }
}
#endif
