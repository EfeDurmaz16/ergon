import ErgonMCP
import SwiftUI

/// What the draft window shows: one text in a SwiftUI `TextEditor`.
@Observable
final class Draft {
    var text = "alpha beta gamma"

    /// The number of characters in the draft.
    var characterCount: Int { text.count }

    /// Put quotation marks around the selected text of the draft.
    @MainActor func quoteSelection() {
        // A TextEditor keeps its selection in the text view under it.
        guard let editor = ErgonLiveObject.textView(for: self) else { return }
        let range = editor.selectedRange()
        guard range.length > 0 else { return }
        // Straight quotes stay straight: this is a change by code, not typing.
        ErgonLiveObject.replace(range, in: editor, with: "\"" + (editor.string as NSString).substring(with: range) + "\"")
    }
}

struct DraftView: View {
    @Bindable var draft: Draft

    var body: some View {
        TextEditor(text: $draft.text)
            .frame(minWidth: 240, minHeight: 200)
            .ergonLive(draft)
    }
}
