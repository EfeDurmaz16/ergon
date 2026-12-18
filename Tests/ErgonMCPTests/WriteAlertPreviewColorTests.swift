#if canImport(AppKit)
import AppKit
@testable import ErgonMCP
import Testing

/// The preview text of the approval sheet. Builds text only: no window, no panel.
@MainActor
struct WriteAlertPreviewColorTests {
    private func color(_ text: NSAttributedString, at needle: String) -> NSColor? {
        let range = (text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    @Test func removedAndAddedLinesAreColoredAndTheTextIsUnchanged() {
        let detail = "Rename the project\n- Acme\n+ Acme Ltd\n-not a removal\n +not an addition\n\nminutes: -5"
        let text = WriteAlert.Prompt.detailText(detail)
        #expect(text.string == detail)
        #expect(color(text, at: "- Acme") == .systemRed)
        #expect(color(text, at: "+ Acme Ltd") == .systemGreen)
        for plain in ["Rename", "-not a removal", " +not an addition", "minutes: -5"] {
            #expect(color(text, at: plain) == .labelColor, "\(plain)")
        }
        #expect(WriteAlert.Prompt.detailText("").string == "")
        #expect(WriteAlert.Prompt.detailText("+ only").string == "+ only")
    }
}
#endif
