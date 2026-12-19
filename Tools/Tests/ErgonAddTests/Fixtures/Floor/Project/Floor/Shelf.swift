/// Books on the shelf while the app runs.
@MainActor
final class Shelf {
    static let shared = Shelf()
    private(set) var books: [String] = []

    /// Puts a book on the shelf and returns how many there are.
    func shelve(_ title: String) -> Int {
        books.append(title)
        return books.count
    }
}

/// The title with its words capitalized.
func titled(_ text: String) -> String { text.capitalized }
