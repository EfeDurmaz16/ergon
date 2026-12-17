import AppIntents
import Ergon

/// Maccy's existing `Get` intent, exposed as a read. The app decides which items a client may see.
enum ClipboardActions {
    static let getItem = "getClipboardItem"

    static func get() throws -> DynamicTool {
        try AppIntentAdapter.read(
            Get.self, name: getItem,
            description: "Return item `number` of Maccy clipboard history, 1 being the newest. Text items only.",
            argument: "number",
            authorize: { (number: Int) in
                await MainActor.run {
                    // Get's own guard admits number == count + 1, which traps. Images would be written to disk.
                    let items = History.shared.items
                    return (1...items.count).contains(number) && items[number - 1].item.imageData == nil
                }
            },
            bind: { intent, number in
                intent.selected = false
                intent.number = number
            })
    }
}

extension HistoryItemAppEntity: ActionOutput {
    public static var actionOutputSchema: JSONValue {
        let field: JSONValue = .object(["type": .array([.string("string"), .string("null")])])
        let names = ["text", "html", "richText", "file", "image"]
        return .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array(names.map { .string($0) }),
            "properties": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, field) })),
        ])
    }

    private enum Field: String, CodingKey { case text, html, richText, file, image }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(text, forKey: .text)
        try fields.encode(html, forKey: .html)
        try fields.encode(richText, forKey: .richText)
        try fields.encode(file?.path, forKey: .file)
        try fields.encode(image?.path, forKey: .image)
    }
}
