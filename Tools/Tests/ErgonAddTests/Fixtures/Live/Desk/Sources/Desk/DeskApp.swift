import SwiftUI

/// A small app with every kind of live receiver a document app has: an NSDocument, an
/// NSTextView subclass, a table in a view controller, two SwiftUI windows with their models, and a
/// value type document.
struct DeskApp: App {
    @State private var library = Library()
    @State private var draft = Draft()

    var body: some Scene {
        WindowGroup("Notes") { LibraryView(library: library) }
        Window("Draft", id: "draft") { DraftView(draft: draft) }
        DocumentGroup(newDocument: MemoFile()) { MemoView(document: $0.$document) }
    }
}
