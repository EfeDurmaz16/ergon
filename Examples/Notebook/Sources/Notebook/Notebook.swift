import ErgonMCP
import SwiftUI

struct Note: Identifiable, Hashable {
    let id: String
    var title: String
    var body: String
    var archived = false
}

/// What the notes window shows. The model keeps the notes and the selection.
///
/// The five `// @ErgonAction` comments below are the whole selection of what AI clients can
/// reach. `ergon add --marked` turns them into MCP tools. Everything else here is the app.
@Observable
final class Notebook {
    var notes = Notebook.sample
    var selection: Set<Note.ID> = []

    var visibleNotes: [Note] { notes.filter { !$0.archived } }
    var archivedCount: Int { notes.filter(\.archived).count }

    // @ErgonAction(.read, receiver: .current)
    /// The titles of the notes in the notebook, without archived ones.
    var noteTitles: [String] { visibleNotes.map(\.title) }

    // @ErgonAction(.read, receiver: .current)
    /// The titles of the notes whose title or text contains the given words.
    func search(for text: String) -> [String] {
        visibleNotes.filter {
            $0.title.localizedCaseInsensitiveContains(text) || $0.body.localizedCaseInsensitiveContains(text)
        }.map(\.title)
    }

    // @ErgonAction(.write, receiver: .current)
    /// Add a note with a title and text. Returns the new note's title.
    func addNote(title: String, body: String) -> String {
        let note = Note(id: UUID().uuidString, title: title, body: body)
        notes.insert(note, at: 0)
        selection = [note.id]
        return note.title
    }

    // @ErgonAction(.write, receiver: .current, context: .selection)
    /// Archive the notes selected in the notebook window. Returns how many were archived.
    func archiveSelectedNotes() -> Int {
        let chosen = selection
        for index in notes.indices where chosen.contains(notes[index].id) { notes[index].archived = true }
        selection = []
        return chosen.count
    }

    // @ErgonAction(.write, strong: true, receiver: .current, context: .selection)
    /// Delete every archived note for good. Returns how many were deleted.
    func deleteArchivedNotes() -> Int {
        let count = archivedCount
        notes.removeAll(where: \.archived)
        return count
    }

    static let sample: [Note] = [
        Note(id: "n1", title: "Launch checklist", body: "Screenshots, changelog, notarize, post."),
        Note(id: "n2", title: "Ideas for 2.0", body: "Tags. Quick capture from the menu bar."),
        Note(id: "n3", title: "Groceries", body: "Coffee, lemons, olive oil."),
        Note(id: "n4", title: "Old meeting notes", body: "Superseded by the launch checklist.", archived: true),
    ]
}

// The selection lives in the model, so the model says what a pinned write is pinned to. If the
// selection or the notes change while the approval sheet is open, the write does not run.
extension Notebook: ErgonContextProviding {
    func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selection, content: notes)
    }
}
