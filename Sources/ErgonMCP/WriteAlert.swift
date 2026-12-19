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

    /// The name the person knows this app by: its display name, else its bundle name, else the
    /// name of the process. Invisible characters are escaped and it is at most 60 characters.
    public static func appName(
        info: [String: Any] = Bundle.main.infoDictionary ?? [:], process: String = ProcessInfo.processInfo.processName
    ) -> String {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return String(PreviewText.visible(name).prefix(60))
            }
        }
        return String(PreviewText.visible(process).prefix(60))
    }

    /// Asks the user to approve one write, as a sheet on `window` or a panel when there is none.
    /// Returns true only for a yes. No answer within `timeout`, a cancelled task, or no running
    /// application all count as no.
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
        let line = PendingWrites.current
        let title = prompt.alert.messageText
        let expiry = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            line?.expired = true
            prompt.cancel()
        }
        defer { expiry.cancel() }
        let approved = await withTaskCancellationHandler {
            if let host { return await prompt.present(on: host) }
            return await prompt.presentStandalone()
        } onCancel: {
            Task { @MainActor in prompt.cancel() }
        }
        // The prompt closed because time ran out, here or in the server: the person did not
        // answer and must not come back to an app that shows nothing happened.
        if !approved, line?.expired == true { ExpiredNotice.shared.add(title: title, requester: requester) }
        return approved
    }

    /// Tells the person that requests ran out of time while they were away. It is a small panel
    /// of its own, not a sheet, so it does not block the app or the next request. Requests that
    /// expire while it is up are added to it.
    @MainActor
    final class ExpiredNotice: NSObject {
        static let shared = ExpiredNotice()
        private(set) var titles: [String] = []
        private var requester = ""
        private var alert: NSAlert?
        /// Puts the panel on screen. Tests replace it; nothing is shown from a test.
        var show: @MainActor (ExpiredNotice) -> Void = { $0.present() }

        var messageText: String {
            titles.count == 1 ? L("A request expired") : L("%lld requests expired", titles.count)
        }

        var informativeText: String {
            let app = WriteAlert.appName()
            if titles.count == 1 {
                return L("%1$@ asked %2$@ for \"%3$@\". Nobody answered in time, so it was not run. Nothing changed.", requester, app, titles[0])
            }
            let shown = titles.prefix(5).map { "\"\($0)\"" }.joined(separator: ", ")
            return L("AI clients asked %1$@ for: %2$@. Nobody answered in time, so none of them ran. Nothing changed.", app, shown)
        }

        func add(title: String, requester: String) {
            titles.append(title)
            self.requester = requester
            show(self)
        }

        func dismiss() {
            alert?.window.orderOut(nil)
            alert = nil
            titles = []
        }

        private func present() {
            guard WriteAlert.applicationIsRunning() else { return }
            let alert = self.alert ?? NSAlert()
            alert.alertStyle = .informational
            alert.messageText = messageText
            alert.informativeText = informativeText
            if self.alert == nil {
                let ok = alert.addButton(withTitle: L("OK"))
                ok.target = self
                ok.action = #selector(pressedOK)
                self.alert = alert
            }
            alert.layout()
            let panel = alert.window
            panel.title = WriteAlert.appName()
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
            (panel as? NSPanel)?.styleMask.insert(.nonactivatingPanel)
            if !panel.isVisible { panel.center() }
            // In front, without taking the keyboard from what the person is doing.
            panel.orderFrontRegardless()
        }

        @objc private func pressedOK() { dismiss() }
    }

    @MainActor
    final class Prompt: NSObject {
        /// How long Approve stays disabled after the prompt appears. A click or key press aimed at
        /// the window just before the prompt appeared must not land on Approve.
        static let armDelay: TimeInterval = 0.7

        let alert = NSAlert()
        private weak var window: NSWindow?
        private var monitor: Any?
        private let appName: String
        /// The app that was in front when the standalone panel came up, to hand the keyboard back.
        private var previousApp: NSRunningApplication?
        private var finished = false
        /// Set while the standalone panel is up.
        private var answer: CheckedContinuation<Bool, Never>?
        /// The writes waiting behind this one. See ``PendingWrites``.
        private let pending: PendingWrites?
        private let waitingLabel = NSTextField(labelWithString: "")
        enum Choice { case deny, approve, denyAll }

        /// What the prompt says about the line behind it. Empty when nothing waits.
        static func waitingText(_ waiting: Int) -> String {
            switch waiting {
            case ...0: ""
            case 1: L("1 more request is waiting. Deny All denies this one and that one.")
            default: L("%lld more requests are waiting. Deny All denies this one and all of those.", waiting)
            }
        }

        var waitingText: String { waitingLabel.stringValue }
        var denyAllButton: NSButton { alert.buttons[2] }

        init(
            _ approval: Approval, requester: String, appName: String = WriteAlert.appName(),
            pending: PendingWrites? = PendingWrites.current
        ) {
            self.pending = pending
            self.appName = appName
            super.init()
            alert.alertStyle = .warning
            alert.messageText = PreviewText.visible(approval.preview.title)
            alert.informativeText = L("%1$@ asked %2$@ to do this. Nothing changes unless you approve.", requester, appName)
            let deny = alert.addButton(withTitle: L("Deny"))
            deny.keyEquivalent = "\r"
            let approve = alert.addButton(withTitle: L("Approve"))
            approve.keyEquivalent = ""
            // Tab cannot reach Approve, so Space cannot approve by accident.
            approve.refusesFirstResponder = true
            approve.isEnabled = false
            approve.setAccessibilityIdentifier("ergon.approve")
            deny.setAccessibilityIdentifier("ergon.deny")
            // Shown only while other requests wait. Never the default, never reachable by Tab.
            let denyAll = alert.addButton(withTitle: L("Deny All"))
            denyAll.keyEquivalent = ""
            denyAll.refusesFirstResponder = true
            denyAll.setAccessibilityIdentifier("ergon.denyAll")
            let detail = Self.detailView(PreviewText.visible(approval.preview.detail))
            waitingLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            waitingLabel.lineBreakMode = .byTruncatingTail
            waitingLabel.setAccessibilityIdentifier("ergon.waiting")
            // The line has its place from the start, so the prompt does not change size, and the
            // buttons do not move under the pointer, when a request joins the line.
            waitingLabel.frame = NSRect(x: 0, y: 0, width: detail.frame.width, height: 18)
            detail.setFrameOrigin(NSPoint(x: 0, y: 24))
            let box = NSView(frame: NSRect(x: 0, y: 0, width: detail.frame.width, height: detail.frame.height + 24))
            box.addSubview(detail)
            box.addSubview(waitingLabel)
            alert.accessoryView = box
            refreshWaiting()
            pending?.changed = { [weak self] in self?.refreshWaiting() }
        }

        private func refreshWaiting() {
            let waiting = finished ? 0 : (pending?.waiting ?? 0)
            waitingLabel.stringValue = Self.waitingText(waiting)
            denyAllButton.isHidden = waiting == 0
        }

        /// What a button means. Deny All also denies every waiting request.
        func choose(_ choice: Choice) {
            if choice == .denyAll { pending?.denyAll() }
            finish(approved: choice == .approve)
        }

        private func choice(for button: NSButton) -> Choice {
            switch alert.buttons.firstIndex(of: button) {
            case 1: .approve
            case 2: .denyAll
            default: .deny
            }
        }

        /// As a sheet on `window`.
        func present(on window: NSWindow) async -> Bool {
            guard !finished else { return false }
            self.window = window
            return await withCheckedContinuation { continuation in
                watchEscape()
                alert.beginSheetModal(for: window) { [weak self] response in
                    self?.cleanUp()
                    if response == .alertThirdButtonReturn { self?.pending?.denyAll() }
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
                let panel = prepareStandalone()
                let front = NSWorkspace.shared.frontmostApplication
                previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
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

        /// The alert's window made ready to stand alone. It is not shown here.
        ///
        /// A menu bar or agent app has no window to attach a sheet to, and the person is working
        /// in another app when the request arrives. So the panel sits above other apps' windows,
        /// comes to the space they are on (also over a full screen app), stays up when this app
        /// is not the active one, and takes the keyboard without the app having to activate,
        /// which macOS may refuse for an app the person did not bring forward. Its title is the
        /// app's name, for VoiceOver and window lists; the text names the app and the client.
        func prepareStandalone() -> NSWindow {
            alert.layout()
            let panel = alert.window
            panel.title = appName
            panel.level = .modalPanel
            panel.hidesOnDeactivate = false
            panel.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
            (panel as? NSPanel)?.styleMask.insert(.nonactivatingPanel)
            (panel as? NSPanel)?.becomesKeyOnlyIfNeeded = false
            panel.center()
            return panel
        }

        @objc private func pressed(_ sender: NSButton) {
            choose(choice(for: sender))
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
                // The app came forward only to ask. With no window of its own left on screen, hand
                // the keyboard back to the app the person was working in.
                if let previousApp, !previousApp.isTerminated, NSApp.isActive,
                    !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain })
                {
                    previousApp.activate(options: [])
                }
                previousApp = nil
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
