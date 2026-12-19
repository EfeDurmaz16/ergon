import Foundation
import Testing

@testable import ErgonScan

/// Effects a member has through what it calls, and through the system it touches. Each case is
/// a shape found in a real app where scan used to suggest `--read`.
@Suite("Effects reached through calls and system services")
struct EffectReachTests {
    static let source = """
        import AppKit

        final class WindowManager {
            static let shared = WindowManager()
            var stacked: [Int] = []

            /// Returns Bool, and moves other apps' windows on the way.
            func restoreStackedWindows(on screen: Int) -> Bool {
                for id in stacked { move(id, to: screen) }
                return !stacked.isEmpty
            }

            private func move(_ id: Int, to screen: Int) {
                let element = AXUIElementCreateApplication(pid_t(id))
                AXUIElementSetAttributeValue(element, "AXPosition" as CFString, screen as CFTypeRef)
            }

            /// Two forwards away from the prompt.
            func ready() -> Bool { check() }
            private func check() -> Bool { askForAccess() }
            private func askForAccess() -> Bool {
                AXIsProcessTrustedWithOptions(nil)
            }

            func requestIntentPermission() -> Bool { true }

            func frontmostName() -> String? { NSWorkspace.shared.frontmostApplication?.localizedName }

            func stackCount() -> Int { stacked.count }

            func describe() -> String {
                let parts = stacked.map { String($0) }
                return parts.joined(separator: ",")
            }

            func refresh() -> Int {
                panel.reloadData()
                return stacked.count
            }
            let panel = Panel()

            func typeReturn() -> Bool {
                CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)?.post(tap: .cghidEventTap)
                return true
            }

            func showPalette() -> Bool {
                paletteWindow.makeKeyAndOrderFront(nil)
                return true
            }
            let paletteWindow = NSWindow()
        }

        final class Panel { }

        struct OpenPalette {
            func perform() -> Bool { WindowManager.shared.showPalette() }
        }
        """

    static let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/WindowManager.swift", text: source)])

    static func hints(_ name: String) throws -> [EffectHint] {
        try #require(report.candidates.first { $0.qualifiedName == name }, "\(name) is not a candidate").effectHints
    }

    @Test func aBoolReturningMemberCarriesWhatItsCalleeDoes() throws {
        let hints = try Self.hints("WindowManager.restoreStackedWindows")
        let reached = try #require(hints.first { $0.code == .accessibility })
        #expect(reached.evidence.hasPrefix("through move: AXUIElement"))
    }

    @Test func aPermissionPromptTwoCallsAwayIsFound() throws {
        #expect(try Self.hints("WindowManager.ready").contains { $0.code == .requestsPermission })
    }

    @Test func aRequestForPermissionIsNamedFromTheCallItMakes() throws {
        let source = "struct Gate {\n    func ready() -> Bool { requestIntentPermission() }\n    func requestIntentPermission() -> Bool { true }\n}"
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Gate.swift", text: source)])
        #expect(report.candidates.first { $0.qualifiedName == "Gate.ready" }?.effectHints.map(\.code) == [.requestsPermission])
    }

    @Test func touchingASystemServiceIsNeverAHintFreeRead() throws {
        #expect(try Self.hints("WindowManager.frontmostName").map(\.code) == [.systemService])
    }

    @Test func windowsEventsAndUnknownCallsAreNamed() throws {
        #expect(try Self.hints("WindowManager.showPalette").contains { $0.code == .presentsUI })
        #expect(try Self.hints("WindowManager.typeReturn").contains { $0.code == .postsEvents })
        let refresh = try Self.hints("WindowManager.refresh")
        #expect(refresh.map(\.code) == [.callsForEffect] && refresh.first?.evidence == "panel.reloadData")
        // Reached from another type, through a shared object.
        #expect(try Self.hints("OpenPalette.perform").contains { $0.code == .presentsUI })
    }

    @Test func plainReadsStayFreeOfHints() throws {
        #expect(try Self.hints("WindowManager.stackCount").isEmpty)
        // Calls on local values and a body's only expression are not statements made for effect.
        #expect(try Self.hints("WindowManager.describe").isEmpty)
    }

    @Test func noHintedCandidateIsSuggestedAsARead() {
        for candidate in Self.report.candidates where !candidate.effectHints.isEmpty && candidate.binding.status == .bindable {
            let line = ReportRenderer.addCommand(candidate)
            #expect(line.contains("--write"), "\(candidate.qualifiedName): \(line)")
        }
    }
}
