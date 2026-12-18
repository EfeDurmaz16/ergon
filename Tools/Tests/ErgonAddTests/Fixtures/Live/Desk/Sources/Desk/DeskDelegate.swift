import AppKit

/// The app delegate: one object for as long as the app runs, holding state no window shows.
final class DeskDelegate: NSObject, NSApplicationDelegate {
    var openedFiles: [String] = []

    /// How many files were opened since the app started.
    var openedFileCount: Int { openedFiles.count }

    /// Forget the files opened so far.
    func clearOpenedFiles() {
        openedFiles = []
    }
}
