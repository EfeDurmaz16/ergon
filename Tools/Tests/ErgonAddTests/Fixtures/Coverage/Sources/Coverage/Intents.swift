import AppIntents
import Foundation

struct NoteEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Note")
    static let defaultQuery = NoteQuery()
    var id: String
    @Property(title: "Title")
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

struct NoteQuery: EntityQuery {
    static let all = ["n1": "Groceries", "n2": "Ideas"]

    func entities(for identifiers: [String]) async throws -> [NoteEntity] {
        identifiers.compactMap { id in Self.all[id].map { NoteEntity(id: id, title: $0) } }
    }

    func suggestedEntities() async throws -> [NoteEntity] { [] }
}

struct TaskEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Task")
    static let defaultQuery = TaskQuery()
    var id: Int
    @Property(title: "Name")
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

struct TaskQuery: EntityQuery {
    func entities(for identifiers: [Int]) async throws -> [TaskEntity] {
        identifiers.filter { $0 < 10 }.map { TaskEntity(id: $0, name: "Task \($0)") }
    }

    func suggestedEntities() async throws -> [TaskEntity] { [] }
}

struct ReadNote: AppIntent {
    static let title: LocalizedStringResource = "Read a note"
    @Parameter(title: "Note")
    var note: NoteEntity
    @Parameter(title: "Uppercase", default: false)
    var uppercase: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: uppercase ? note.title.uppercased() : note.title)
    }
}

struct MergeNotes: AppIntent {
    static let title: LocalizedStringResource = "Merge notes"
    @Parameter(title: "Notes")
    var notes: [NoteEntity]

    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> {
        .result(value: NoteEntity(id: notes.map(\.id).joined(separator: "+"), title: notes.map(\.title).joined(separator: " and ")))
    }
}

struct TaskName: AppIntent {
    static let title: LocalizedStringResource = "Name of a task"
    @Parameter(title: "Task")
    var task: TaskEntity

    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: task.name) }
}

struct TouchNote: AppIntent {
    static let title: LocalizedStringResource = "Touch a note"
    @Parameter(title: "Note")
    var note: NoteEntity
    @Parameter(title: "When")
    var when: Date?

    func perform() async throws -> some IntentResult { .result() }
}

/// Throws an error that carries a sentence for the user.
struct FailingIntent: AppIntent {
    static let title: LocalizedStringResource = "Failing intent"
    @Parameter(title: "Name") var name: String
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if name.isEmpty { throw AccessError.locked("Intent") }
        return .result(value: name)
    }
}

/// An App Enum: the cases the system shows in a picker.
enum Urgency: String, AppEnum {
    case low, normal, urgent

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Priority")
    static let caseDisplayRepresentations: [Urgency: DisplayRepresentation] = [
        .low: "Low", .normal: "Normal", .urgent: "Urgent",
    ]
}

/// An entity the system finds by a typed string as well as by id.
struct TagEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tag")
    static let defaultQuery = TagQuery()
    var id: String
    @Property(title: "Name")
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

struct TagQuery: EntityStringQuery {
    static let all = ["t1": "Home", "t2": "Work", "t3": "Homework"]

    func entities(for identifiers: [String]) async throws -> [TagEntity] {
        identifiers.compactMap { id in Self.all[id].map { TagEntity(id: id, name: $0) } }
    }

    func entities(matching string: String) async throws -> [TagEntity] {
        Self.all.filter { $0.value.localizedCaseInsensitiveContains(string) }
            .sorted { $0.key < $1.key }.map { TagEntity(id: $0.key, name: $0.value) }
    }

    func suggestedEntities() async throws -> [TagEntity] { [] }
}

/// The fixed list a parameter's picker offers.
struct ColorOptions: DynamicOptionsProvider {
    func results() async throws -> [String] { ["red", "green", "blue"] }
}

struct FileTask: AppIntent {
    static let title: LocalizedStringResource = "File a task"
    static let description = IntentDescription("Files a task under a tag with a priority and a color.")

    @Parameter(title: "Title", description: "What the task is called")
    var name: String
    @Parameter(title: "Tag")
    var tag: TagEntity
    @Parameter(title: "Priority", default: .normal)
    var priority: Urgency
    @Parameter(title: "Color", optionsProvider: ColorOptions())
    var color: String?
    @Parameter(title: "Copies", default: 1, inclusiveRange: (1, 5))
    var copies: Int

    static var parameterSummary: some ParameterSummary {
        Summary("File \(\.$name) under \(\.$tag)") {
            \.$priority
            \.$color
            \.$copies
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: "\(name) [\(tag.name)] \(priority.rawValue) \(color ?? "none") x\(copies)")
    }
}

struct JoinTags: AppIntent {
    static let title: LocalizedStringResource = "Join tags"
    static let description = IntentDescription("Joins the names of several tags, in the order given.")
    @Parameter(title: "Tags")
    var tags: [TagEntity]

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: tags.map(\.name).joined(separator: "+"))
    }
}
