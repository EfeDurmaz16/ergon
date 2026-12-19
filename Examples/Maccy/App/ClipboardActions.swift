import AppIntents
import ErgonCore

/// Maccy's existing `Get` intent, exposed as a read. The app decides which items a client may see.
enum ClipboardActions {
    static let getItem = "getClipboardItem"

    static var all: [DynamicTool] { (try? get()).map { [$0] } ?? [] }

    private static var loaded = false

    /// App policy. Get's own guard admits number == count + 1, which traps, and image items are written to disk.
    static func allows(_ number: Int) async -> Bool {
        if !loaded {
            guard (try? await History.shared.load()) != nil else { return false }
            loaded = true
        }
        let items = History.shared.items
        return number >= 1 && number <= items.count && items[number - 1].item.imageData == nil
    }

    static func get() throws -> DynamicTool {
        try AppIntentAdapter.read(
            Get.self, name: getItem,
            description: "Return item `number` of Maccy clipboard history, 1 being the newest. Text items only.",
            argument: "number",
            authorize: { (number: Int) in await allows(number) },
            bind: { intent, number in
                intent.selected = false
                intent.number = number
            },
            map: { ClipboardItem(text: $0.text, html: $0.html, richText: $0.richText, file: $0.file?.path) })
    }
}

/// What a client sees of `HistoryItemAppEntity`. Image paths are left out on purpose.
struct ClipboardItem: ActionOutputObject {
    let text: String?
    let html: String?
    let richText: String?
    let file: String?
    static let actionOutputFields: [OutputField] = [
        .optional("text", String.self), .optional("html", String.self),
        .optional("richText", String.self), .optional("file", String.self),
    ]
}
