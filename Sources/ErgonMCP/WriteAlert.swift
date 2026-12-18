#if canImport(AppKit)
import AppKit
import ErgonCore

/// The app's own approval prompt for a staged write: an `NSAlert` sheet on the app's window, or a
/// standalone panel when the app has no visible window, as a menu bar app often has none.
///
/// Pass it as `confirmWrite`. Deny is the default button and Escape denies. Approve has no key
/// equivalent and never takes keyboard focus, so only a deliberate click approves. If the task is
/// cancelled, for example because the client disconnected, the prompt closes and the answer is deny.
/// A prompt nobody answers closes as deny after `timeout`.
///
///     confirmWrite: { approval in
///         await WriteAlert.confirm(approval, attachedTo: NSApp.mainWindow)
///     }
public enum WriteAlert {
    /// False in a process that never started AppKit, such as `<App> mcp` with no live socket,
    /// where `NSApp` is nil and reading it traps. Replaceable in tests.
    @MainActor static var applicationIsRunning: () -> Bool = { NSApp != nil }

    /// Who the prompt says is asking. With several clients connected, the user should see which
    /// one this is: the name the client gave in `initialize`, shown as its own claim, with
    /// invisible characters escaped and at most 40 characters. "An AI client" when it gave none.
    public static func requester(named name: String? = MCPCaller.name) -> String {
        guard let name, !name.isEmpty else { return L("An AI client") }
        return L("An AI client that calls itself \"%@\"", String(PreviewText.visible(name).prefix(40)))
    }

    @MainActor
    public static func confirm(
        _ approval: Approval, attachedTo window: NSWindow?, requester: String = WriteAlert.requester(),
        timeout: Duration = .seconds(300)
    ) async -> Bool {
        // No application, no prompt: deny.
        guard applicationIsRunning() else { return false }
        guard !Task.isCancelled else { return false }
        // An app launched from a terminal may have no key or main window until it is activated.
        let visible = NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain && $0.attachedSheet == nil }
        let host = (window?.isVisible == true ? window : nil) ?? NSApp.keyWindow ?? NSApp.mainWindow ?? visible
        let prompt = Prompt(approval, requester: requester)
        let expiry = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { prompt.cancel() }
        }
        defer { expiry.cancel() }
        return await withTaskCancellationHandler {
            if let host { return await prompt.present(on: host) }
            return await prompt.presentStandalone()
        } onCancel: {
            Task { @MainActor in prompt.cancel() }
        }
    }

    @MainActor
    final class Prompt: NSObject {
        /// How long Approve stays disabled after the prompt appears. A click or key press aimed at
        /// the window just before the prompt appeared must not land on Approve.
        static let armDelay: TimeInterval = 0.7

        let alert = NSAlert()
        private weak var window: NSWindow?
        private var monitor: Any?
        private var finished = false
        /// Set while the standalone panel is up.
        private var answer: CheckedContinuation<Bool, Never>?

        init(_ approval: Approval, requester: String) {
            super.init()
            alert.alertStyle = .warning
            alert.messageText = PreviewText.visible(approval.preview.title)
            alert.informativeText = L("%1$@ asked %2$@ to do this. Nothing changes unless you approve.", requester, ProcessInfo.processInfo.processName)
            let deny = alert.addButton(withTitle: L("Deny"))
            deny.keyEquivalent = "\r"
            let approve = alert.addButton(withTitle: L("Approve"))
            approve.keyEquivalent = ""
            // Tab cannot reach Approve, so Space cannot approve by accident.
            approve.refusesFirstResponder = true
            approve.isEnabled = false
            approve.setAccessibilityIdentifier("ergon.approve")
            deny.setAccessibilityIdentifier("ergon.deny")
            alert.accessoryView = Self.detailView(PreviewText.visible(approval.preview.detail))
        }

        /// As a sheet on `window`.
        func present(on window: NSWindow) async -> Bool {
            guard !finished else { return false }
            self.window = window
            return await withCheckedContinuation { continuation in
                watchEscape()
                alert.beginSheetModal(for: window) { [weak self] response in
                    self?.cleanUp()
                    continuation.resume(returning: response == .alertSecondButtonReturn)
                }
                // Keyboard focus starts on Deny too.
                alert.window.makeFirstResponder(alert.buttons.first)
                NSApp.requestUserAttention(.informationalRequest)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.armDelay) { [weak self] in
                    MainActor.assumeIsolated { self?.arm() }
                }
            }
        }

        /// As its own panel in front of every other window, for an app with no visible window.
        func presentStandalone() async -> Bool {
            guard !finished else { return false }
            return await withCheckedContinuation { continuation in
                answer = continuation
                for button in alert.buttons {
                    button.target = self
                    button.action = #selector(pressed(_:))
                }
                alert.layout()
                let panel = alert.window
                panel.level = .modalPanel
                panel.hidesOnDeactivate = false
                // macOS may refuse to activate an app the user did not bring forward. A
                // non-activating panel still takes the keyboard, so Return and Escape deny.
                (panel as? NSPanel)?.styleMask.insert(.nonactivatingPanel)
                panel.center()
                watchEscape()
                // macOS 13 has only the older call; it brings the panel forward the same way here.
                if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
                panel.makeFirstResponder(alert.buttons.first)
                NSApp.requestUserAttention(.criticalRequest)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.armDelay) { [weak self] in
                    MainActor.assumeIsolated { self?.arm() }
                }
            }
        }

        @objc private func pressed(_ sender: NSButton) {
            finish(approved: sender === alert.buttons.last)
        }

        /// Let Approve be clicked. Called once the prompt has been on screen for ``armDelay``.
        func arm() {
            guard !finished else { return }
            alert.buttons.first { $0.accessibilityIdentifier() == "ergon.approve" }?.isEnabled = true
        }

        func cancel() {
            finish(approved: false)
        }

        private func finish(approved: Bool) {
            guard !finished else { return }
            finished = true
            if let answer {
                self.answer = nil
                cleanUp()
                alert.window.orderOut(nil)
                answer.resume(returning: approved)
            } else if let window, alert.window.sheetParent != nil {
                // The sheet's handler resumes with the code, so a cancelled sheet is always denied.
                window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
            }
        }

        /// Escape denies even if focus moved away from Deny.
        private func watchEscape() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53, event.window === self.alert.window else { return event }
                self.cancel()
                return nil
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
                text.textStorage?.setAttributedString(detailText(detail))
                text.setAccessibilityIdentifier("ergon.preview")
            }
            return scroll
        }

        /// The preview text, with a line that starts with "- " in red and one that starts with
        /// "+ " in green, as a before and after preview writes them. The marks stay in the text,
        /// so the color adds nothing a reader who cannot see it would miss.
        static func detailText(_ detail: String) -> NSAttributedString {
            let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            let out = NSMutableAttributedString()
            let lines = detail.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                let color: NSColor = line.hasPrefix("- ") ? .systemRed : line.hasPrefix("+ ") ? .systemGreen : .labelColor
                out.append(NSAttributedString(
                    string: line + (index < lines.count - 1 ? "\n" : ""), attributes: [.font: font, .foregroundColor: color]))
            }
            return out
        }
    }
}
#endif
