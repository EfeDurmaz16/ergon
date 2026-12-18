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
        let scroll = try #require(prompt.alert.accessoryView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let detail = try #require(scroll.documentView as? NSTextView).string
        #expect(prompt.alert.messageText == #"Send \u{202E}evil"#)
        #expect(detail == #"{"to":"\u{202E}moc.live@bob"}"#)
    }

    @Test func thePromptNamesTheClientAsAClaimAndCannotBeSpoofedByItsName() {
        #expect(WriteAlert.requester(named: nil) == "An AI client")
        #expect(WriteAlert.requester(named: "") == "An AI client")
        #expect(WriteAlert.requester(named: "Codex") == #"An AI client that calls itself "Codex""#)
        let spoof = WriteAlert.requester(named: "You\u{202E}" + String(repeating: "x", count: 80))
        #expect(!spoof.contains("\u{202E}") && spoof.count < 80)
        // Inside a write the default is the client that asked.
        MCPCaller.$name.withValue("Claude") {
            #expect(WriteAlert.requester() == #"An AI client that calls itself "Claude""#)
        }
    }
}
#endif

#if canImport(AppKit)
@MainActor
struct WriteAlertArmTests {
    @Test func approveStartsDisabledSoAClickAlreadyInFlightCannotApprove() {
        _ = NSApplication.shared
        let approval = Approval(
            id: UUID(), intent: "", toolName: "save", preview: ActionPreview(title: "Save", detail: "x"),
            isReversible: false, argumentsJSON: "{}", idempotencyKey: "k")
        let prompt = WriteAlert.Prompt(approval, requester: "An AI client")
        let approve = prompt.alert.buttons[1]
        #expect(approve.title == "Approve" && !approve.isEnabled)
        #expect(prompt.alert.buttons[0].isEnabled)
        #expect(WriteAlert.Prompt.armDelay >= 0.5)
        prompt.arm()
        #expect(approve.isEnabled)
    }
}
#endif

#if canImport(AppKit)
@MainActor
@Suite(.serialized)
struct WriteAlertWithoutAppKitTests {
    /// `<App> mcp` without a live socket never starts AppKit, so NSApp is nil there. Reading it
    /// trapped; a prompt that cannot be shown must deny instead.
    @Test func withNoApplicationTheWriteIsDeniedWithoutTouchingNSApp() async {
        let saved = WriteAlert.applicationIsRunning
        WriteAlert.applicationIsRunning = { false }
        defer { WriteAlert.applicationIsRunning = saved }
        let approval = Approval(
            id: UUID(), intent: "", toolName: "save", preview: ActionPreview(title: "Save", detail: "x"),
            isReversible: false, argumentsJSON: "{}", idempotencyKey: "k")
        #expect(await WriteAlert.confirm(approval, attachedTo: nil) == false)
    }
}
#endif
