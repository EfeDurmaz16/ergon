#if canImport(AppKit)
import AppKit
@testable import ErgonMCP
import Foundation
import Testing

/// The test process has no windows, like a menu bar app, so the prompt must stand on its own.
/// These tests put a real panel on screen, so they run only with ERGON_UI_TESTS=1, never in a
/// plain `swift test` on someone's working machine.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERGON_UI_TESTS"] == "1"))
struct WriteAlertTests {
    private let approval = Approval(
        id: UUID(), intent: "", toolName: "save", preview: ActionPreview(title: "Save the note", detail: "text: hello"),
        isReversible: false, argumentsJSON: "{}", idempotencyKey: "k")

    private func panel() async throws -> NSWindow {
        for _ in 0..<200 {
            if let window = NSApp.windows.first(where: { $0.isVisible && Self.button("ergon.approve", in: $0) != nil }) {
                return window
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }

    /// Approve stays disabled for ``WriteAlert/Prompt/armDelay`` after the prompt appears.
    private func armed(_ button: NSButton) async throws {
        for _ in 0..<200 where !button.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        #expect(button.isEnabled)
    }

    private static func button(_ id: String, in window: NSWindow) -> NSButton? {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.accessibilityIdentifier() == id { return button }
            return view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    @Test func withNoWindowAStandalonePanelAsksAndOnlyApproveApproves() async throws {
        _ = NSApplication.shared
        let answer = Task { await WriteAlert.confirm(approval, attachedTo: nil, timeout: .seconds(10)) }
        let window = try await panel()
        let approve = try #require(Self.button("ergon.approve", in: window))
        #expect(!approve.isEnabled)
        try await armed(approve)
        let deny = try #require(Self.button("ergon.deny", in: window))
        #expect(window.sheetParent == nil && window.level == .modalPanel)
        #expect(deny.keyEquivalent == "\r" && approve.keyEquivalent.isEmpty)
        #expect(approve.refusesFirstResponder && window.firstResponder === deny)
        approve.performClick(nil)
        #expect(await answer.value)
        #expect(!window.isVisible)

        let denied = Task { await WriteAlert.confirm(approval, attachedTo: nil, timeout: .seconds(10)) }
        let second = try await panel()
        try #require(Self.button("ergon.deny", in: second)).performClick(nil)
        #expect(await denied.value == false)
    }

    @Test func cancellingTheTaskClosesThePanelAsDeny() async throws {
        _ = NSApplication.shared
        let answer = Task { await WriteAlert.confirm(approval, attachedTo: nil, timeout: .seconds(10)) }
        let window = try await panel()
        answer.cancel()
        #expect(await answer.value == false)
        #expect(!window.isVisible)
    }

    @Test func aPromptNobodyAnswersClosesAsDenyAfterTheTimeout() async throws {
        _ = NSApplication.shared
        let answer = Task { await WriteAlert.confirm(approval, attachedTo: nil, timeout: .milliseconds(400)) }
        let window = try await panel()
        #expect(await answer.value == false)
        #expect(!window.isVisible)
    }
}
#endif
