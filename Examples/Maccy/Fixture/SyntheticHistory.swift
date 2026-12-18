#if DEBUG
import AppKit

/// Test fixture, not app code. With `enable-testing`, Maccy keeps history in memory and
/// preferences in a separate suite, so these items never touch real history or the pasteboard.
enum SyntheticHistory {
    static let texts = ["Ergon synthetic item one", "Ergon synthetic item two", "İkinci uygulama: Maccy"]

    static func seed() {
        for (offset, text) in texts.enumerated() {
            let item = HistoryItem(contents: [
                HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8))
            ])
            // Later entries are newer, so the last text is item 1.
            item.firstCopiedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(offset))
            item.lastCopiedAt = item.firstCopiedAt
            item.title = item.generateTitle()
            try? History.shared.insertIntoStorage(item)
        }
    }
}
#endif
