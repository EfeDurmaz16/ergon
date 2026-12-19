#if os(macOS)
import AppKit
@testable import ErgonCore
import UniformTypeIdentifiers
import Foundation
import Testing

@testable import ErgonMCP

/// Draws the approval prompt off screen, the way the user sees it for a write that shows its
/// changes. Nothing is put on screen. scripts/render-doc-images.sh keeps the image for the docs.
@Suite @MainActor struct ApprovalImageTests {
    static func png(_ prompt: WriteAlert.Prompt) -> Data? {
        let alert = prompt.alert
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let frame = alert.window.contentView?.superview ?? alert.window.contentView,
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
        else { return nil }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        // An alert draws on a material that an off-screen capture leaves clear, so the text would
        // sit on nothing. Put the window color under it.
        let image = NSImage(size: frame.bounds.size)
        image.lockFocus()
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: frame.bounds, xRadius: 12, yRadius: 12).fill()
        }
        bitmap.draw(in: frame.bounds)
        image.unlockFocus()
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    /// A menu bar or agent app (accessory policy, no window of its own) has nothing to attach a
    /// sheet to. The prompt is then its own panel. Nothing is put on screen here: the panel is
    /// prepared, not shown.
    @Test func anAppWithNoWindowGetsAPanelThatNamesItAndFloatsOverTheActiveSpace() throws {
        let app = NSApplication.shared
        let policy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
        defer { app.setActivationPolicy(policy) }
        #expect(app.windows.filter(\.isVisible).isEmpty)
        let approval = Approval(
            id: UUID(), intent: "", toolName: "moveLeft", preview: ActionPreview(title: "Move Window Left", detail: "{}"),
            isReversible: false, argumentsJSON: "{}", idempotencyKey: "k")
        let prompt = WriteAlert.Prompt(approval, requester: WriteAlert.requester(named: "Codex"), appName: "AeroSpace")
        // With no parent window the text is all that says which app and which client.
        #expect(prompt.alert.informativeText.contains(#"calls itself "Codex" asked AeroSpace to do this"#))
        let panel = prompt.prepareStandalone()
        #expect(panel.title == "AeroSpace")
        #expect(!panel.isVisible, "preparing the panel must not show it")
        // In front of other apps' windows, on the space and over the full screen app the person is in.
        #expect(panel.level == .modalPanel && !panel.hidesOnDeactivate)
        #expect(panel.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]))
        // It takes the keyboard without the app having to become the active app.
        #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.canBecomeKey)
        // Return denies, and Approve cannot be reached or pressed yet.
        let approve = try #require(prompt.alert.buttons.first { $0.title == "Approve" })
        #expect(prompt.alert.buttons[0].title == "Deny" && prompt.alert.buttons[0].keyEquivalent == "\r")
        #expect(!approve.isEnabled && approve.refusesFirstResponder)
    }

    /// Requests that ran out of time are told to the person in one small panel: what was asked,
    /// by whom, and that nothing ran. Nothing is shown here: the panel's `show` is replaced.
    @Test func expiredRequestsAreToldToThePersonInOnePlace() {
        let notice = WriteAlert.ExpiredNotice()
        var shown = 0
        notice.show = { _ in shown += 1 }
        notice.add(title: "Move Window Left", requester: WriteAlert.requester(named: "Codex"))
        #expect(notice.messageText == "A request expired")
        #expect(notice.informativeText.contains(#"calls itself "Codex" asked"#) && notice.informativeText.contains(#"for "Move Window Left". Nobody answered in time, so it was not run. Nothing changed."#))
        notice.add(title: "Restore", requester: WriteAlert.requester(named: "Claude"))
        #expect(notice.messageText == "2 requests expired" && shown == 2)
        #expect(notice.informativeText.contains(#""Move Window Left", "Restore""#) && notice.informativeText.contains("none of them ran"))
        notice.dismiss()
        #expect(notice.titles.isEmpty)
    }

    /// The name a person knows the app by, not the name of its executable file.
    @Test func theAppIsNamedAsThePersonKnowsIt() {
        #expect(WriteAlert.appName(info: ["CFBundleDisplayName": "Stats", "CFBundleName": "stats-bin"], process: "x") == "Stats")
        #expect(WriteAlert.appName(info: ["CFBundleName": "Rectangle"], process: "x") == "Rectangle")
        #expect(WriteAlert.appName(info: [:], process: "aerospace-server") == "aerospace-server")
        #expect(WriteAlert.appName(info: ["CFBundleDisplayName": "  "], process: "tool") == "tool")
        #expect(WriteAlert.appName(info: ["CFBundleDisplayName": String(repeating: "a", count: 90)], process: "x").count == 60)
        #expect(!WriteAlert.appName(info: ["CFBundleDisplayName": "Good\u{202E}evil"], process: "x").unicodeScalars.contains("\u{202E}"))
    }

    @Test func thePromptShowsWhoAsksWhatChangesAndTwoButtons() throws {
        _ = NSApplication.shared
        let before = "pear\napple\nplum\napple\n\nkeep this line"
        let after = "apple\napple\npear\nplum\n\nkeep this line"
        let preview = ActionPreview.changes("Sort Selected Lines", from: before, to: after, name: "groceries.txt")
        let approval = Approval(
            id: UUID(), intent: "", toolName: "sortSelectedLines", preview: preview, isReversible: false, argumentsJSON: "{}",
            idempotencyKey: "k")
        let prompt = WriteAlert.Prompt(approval, requester: WriteAlert.requester(named: "Codex"))
        #expect(prompt.alert.messageText == "Sort Selected Lines")
        #expect(prompt.alert.informativeText.hasPrefix(#"An AI client that calls itself "Codex" asked"#))
        #expect(prompt.alert.buttons.filter { !$0.isHidden }.map(\.title) == ["Deny", "Approve"])
        #expect(preview.detail.hasPrefix("groceries.txt: ") && preview.detail.contains("from line 1.") && preview.detail.contains("pear"))
        // For the picture only: a test process is not an app, so it has no app name or icon, and
        // Approve is armed, as it is after the prompt has been up for a moment.
        prompt.alert.informativeText = L("%1$@ asked %2$@ to do this. Nothing changes unless you approve.", WriteAlert.requester(named: "Codex"), "Sheaf")
        prompt.alert.icon = NSWorkspace.shared.icon(for: .applicationBundle)
        prompt.arm()
        let png = try #require(Self.png(prompt))
        #expect(png.count > 5_000)
        if let folder = ProcessInfo.processInfo.environment["ERGON_DOC_IMAGES"] {
            try png.write(to: URL(filePath: folder).appending(path: "approval-changes.png"))
        }
    }
}
#endif
