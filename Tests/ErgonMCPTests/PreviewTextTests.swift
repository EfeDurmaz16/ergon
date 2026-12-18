import ErgonMCP
import Testing

struct PreviewTextTests {
    @Test func invisibleAndReorderingCharactersAreShownAsEscapes() {
        // U+202E reverses what follows, so a raw prompt would read "to: alice@example.com".
        let spoof = "to: \u{202E}moc.elpmaxe@ecila\u{202C} amount: 1\u{200B}0"
        let shown = PreviewText.visible(spoof)
        #expect(shown == #"to: \u{202E}moc.elpmaxe@ecila\u{202C} amount: 1\u{200B}0"#)
        #expect(!shown.unicodeScalars.contains { $0.properties.generalCategory == .format })
    }

    @Test func ordinaryTextIncludingOtherScriptsIsUnchanged() {
        let text = "Dis randevusu, Fri 09:00\n\tשלום مرحبا 日本語 e\u{301}"
        #expect(PreviewText.visible(text) == text)
    }
}

#if canImport(AppKit)
import AppKit
@testable import ErgonMCP
import Foundation

@MainActor
struct WriteAlertTextTests {
    @Test func thePromptNeverRendersAReorderingCharacter() throws {
        _ = NSApplication.shared
        let approval = Approval(
            id: UUID(), intent: "", toolName: "send",
            preview: ActionPreview(title: "Send \u{202E}evil", detail: #"{"to":"\#u{202E}moc.live@bob"}"#),
            isReversible: false, argumentsJSON: "{}", idempotencyKey: "k")
        let prompt = WriteAlert.Prompt(approval, requester: "An AI client")
        let scroll = try #require(prompt.alert.accessoryView as? NSScrollView)
        let detail = try #require(scroll.documentView as? NSTextView).string
        #expect(prompt.alert.messageText == #"Send \u{202E}evil"#)
        #expect(detail == #"{"to":"\u{202E}moc.live@bob"}"#)
    }
}
#endif
