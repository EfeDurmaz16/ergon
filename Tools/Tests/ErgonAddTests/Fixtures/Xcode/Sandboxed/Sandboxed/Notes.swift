/// Notes kept while the app runs.
final class NoteBook {
    static let shared = NoteBook()
    private(set) var notes: [String] = []

    /// Adds a note and returns how many there are.
    func addNote(_ text: String) -> Int {
        notes.append(text)
        return notes.count
    }
}
