import ErgonMCP

// What the approval sheet says for the two writes that remove something. Without these the
// sheet shows the tool name and the selected rows. `ergon add <id> --write --preview` asks for
// each protocol, and `Notebook mcp --check` warns when a conformance is missing.
extension ErgonActions: ErgonPreviewArchiveSelectedNotes, ErgonPreviewDeleteArchivedNotes {
    static func previewArchiveSelectedNotes(receiver: Notebook) -> ActionPreview {
        let titles = receiver.visibleNotes.filter { receiver.selection.contains($0.id) }.map(\.title)
        return ActionPreview(
            title: titles.count == 1 ? "Archive 1 note" : "Archive \(titles.count) notes",
            detail: titles.isEmpty ? "No note is selected." : titles.joined(separator: "\n"))
    }

    static func previewDeleteArchivedNotes(receiver: Notebook) -> ActionPreview {
        let titles = receiver.notes.filter(\.archived).map(\.title)
        return ActionPreview(
            title: titles.count == 1 ? "Delete 1 archived note for good" : "Delete \(titles.count) archived notes for good",
            detail: titles.isEmpty ? "There are no archived notes." : titles.joined(separator: "\n"))
    }
}
