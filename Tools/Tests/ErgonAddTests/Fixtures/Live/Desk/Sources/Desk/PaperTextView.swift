import AppKit
import ErgonMCP

final class PaperTextView: NSTextView {
    /// Make the selected text uppercase.
    @IBAction func uppercaseSelection(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { return }
        ErgonLiveObject.replace(range, in: self, with: (string as NSString).substring(with: range).uppercased(), actionName: "Uppercase")
    }
}
