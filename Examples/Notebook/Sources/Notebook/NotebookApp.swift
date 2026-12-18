import ErgonAccess
import ErgonMCP
import SwiftUI

struct NotebookApp: App {
    @State private var notebook = Notebook()

    var body: some Scene {
        WindowGroup("Notebook") {
            NotebookView(notebook: notebook)
                // Lets actions with `receiver: .current` find the notebook this window shows.
                .ergonLive(notebook)
        }
        // Where the person using the app sees what AI apps can reach, and turns it off.
        Settings {
            ErgonAccessView(
                name: "Notebook", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
        }
    }
}

struct NotebookView: View {
    @Bindable var notebook: Notebook

    var body: some View {
        NavigationSplitView {
            List(notebook.visibleNotes, selection: $notebook.selection) { note in
                Text(note.title)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                if notebook.archivedCount > 0 {
                    Text("\(notebook.archivedCount) archived")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            }
        } detail: {
            if let note = notebook.visibleNotes.first(where: { notebook.selection.contains($0.id) }),
                notebook.selection.count == 1
            {
                VStack(alignment: .leading, spacing: 8) {
                    Text(note.title).font(.title2.weight(.semibold))
                    Text(note.body).foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            } else {
                Text(notebook.selection.isEmpty ? "Select a note" : "\(notebook.selection.count) notes selected")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 560, minHeight: 340)
    }
}
