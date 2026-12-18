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
