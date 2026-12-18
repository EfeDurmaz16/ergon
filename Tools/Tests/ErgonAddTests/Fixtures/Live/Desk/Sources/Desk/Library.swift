import ErgonMCP
import SwiftUI

struct Note: Identifiable, Hashable {
    let id: String
    var title: String
}

/// What a notes window shows. The model keeps the selection, as a SwiftUI `List(selection:)` does.
@Observable
final class Library {
    var notes = [Note(id: "n1", title: "Groceries"), Note(id: "n2", title: "Ideas"), Note(id: "n3", title: "Travel")]
    var selection: Set<Note.ID> = []

    /// The titles of all notes in the front notes window.
    var noteTitles: [String] { notes.map(\.title) }

    /// Delete the notes selected in the front notes window.
    func deleteSelectedNotes() {
        notes.removeAll { selection.contains($0.id) }
        selection = []
    }
}

// The selection lives in the model, so the model says what a write is pinned to.
extension Library: ErgonContextProviding {
    func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selection, content: notes)
    }
}

struct LibraryView: View {
    @Bindable var library: Library

    var body: some View {
        List(library.notes, selection: $library.selection) { Text($0.title) }
            .frame(minWidth: 240, minHeight: 200)
            .ergonLive(library)
    }
}
