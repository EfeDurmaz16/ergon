import ErgonMCP
import SwiftUI
import UniformTypeIdentifiers

/// A value type document, as a SwiftUI `DocumentGroup` uses. There is no object to find again,
/// so the view that edits it hands Ergon its binding.
struct MemoFile: FileDocument, Hashable {
    static var readableContentTypes: [UTType] { [.plainText] }

    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    /// The number of lines in the open memo.
    var lineCount: Int {
        text.isEmpty ? 0 : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
    }

    /// Remove the empty lines from the open memo.
    mutating func removeEmptyLines() {
        text = text.split(whereSeparator: \.isNewline).joined(separator: "\n")
    }
}

struct MemoView: View {
    @Binding var document: MemoFile

    var body: some View {
        TextEditor(text: $document.text)
            .frame(minWidth: 240, minHeight: 200)
            .ergonLive($document)
    }
}
