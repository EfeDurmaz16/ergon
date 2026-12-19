import AppKit
import ErgonMCP

final class PaperTextView: NSTextView {
    /// Make the selected text uppercase.
    @IBAction func uppercaseSelection(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { return }
        ErgonLiveObject.replace(range, in: self, with: (string as NSString).substring(with: range).uppercased(), actionName: "Uppercase")
    }

    /// Reverse the order of all lines.
    @IBAction func reverseLines(_ sender: Any?) {
        let reversed = string.components(separatedBy: "\n").reversed().joined(separator: "\n")
        ErgonLiveObject.replace(NSRange(location: 0, length: (string as NSString).length), in: self, with: reversed)
    }

    // The rule the Text menu follows: a document that cannot be edited has both commands gray.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(uppercaseSelection(_:)), #selector(reverseLines(_:)): isEditable
        default: super.validateUserInterfaceItem(item)
        }
    }
}
