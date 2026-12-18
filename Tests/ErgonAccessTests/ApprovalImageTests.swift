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
