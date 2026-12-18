import Testing
@testable import ErgonScan

/// The words a tool is published with come from the source, and scan says when there are too few.
@Suite("Descriptions")
struct DescriptionTests {
    static let report = ErgonScanner.scan(sources: [
        SourceFile(path: "Sources/App/Store.swift", text: #"""
        import AppIntents
        struct Store {
            static let shared = Store()
            /// Hours logged on a project,
            /// rounded to a quarter hour.
            ///
            /// Longer notes that a tool description leaves out.
            /// - Parameter project: The project's exact name.
            /// - Returns: The total in hours.
            func hours(on project: String, since day: Int = 7) -> Double { 0 }
            /// Finds entries.
            /// - Parameters:
            ///   - text: Words to look for.
            ///   - limit: The most entries to return.
            /// - Throws: When the store is closed.
            func find(_ text: String, limit: Int) -> [String] { [] }
            func total() -> Int { 0 }
            /// Totals.
            func sum() -> Int { 0 }
        }
        /// Keeps what was copied. Longer notes follow.
        struct Shelf {
            static let shared = Shelf()
            var count: Int { 0 }
            func items(matching text: String, newest: Bool = true) -> [String] { [] }
            func clear() {}
        }
        struct TagEntity: AppEntity {
            static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tag")
            static let defaultQuery = TagQuery()
            var id: String
            var displayRepresentation: DisplayRepresentation { "\(id)" }
        }
        struct TagQuery: EntityStringQuery {
            func entities(for identifiers: [String]) async throws -> [TagEntity] { [] }
            func entities(matching string: String) async throws -> [TagEntity] { [] }
        }
        struct PlainEntity: AppEntity {
            static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Plain")
            static let defaultQuery = PlainQuery()
            var id: String
            var displayRepresentation: DisplayRepresentation { "\(id)" }
        }
        struct PlainQuery: EntityQuery {
            func entities(for identifiers: [String]) async throws -> [PlainEntity] { [] }
        }
        struct Options: DynamicOptionsProvider {
            func results() async throws -> [String] { [] }
        }
        struct FileTask: AppIntent {
            static let title: LocalizedStringResource = "File a task"
            @Parameter(title: "Task name", description: "What the task is called")
            var name: String
            @Parameter(title: "Tag")
            var tag: TagEntity
            @Parameter(title: "Plain")
            var plain: PlainEntity
            @Parameter(title: "Color", optionsProvider: Options())
            var color: String?
            @Parameter(title: "Copies", default: 1, inclusiveRange: (1, 5))
            var copies: Int
            static var parameterSummary: some ParameterSummary {
                Summary("File \(\.$name) under \(\.$tag)") { \.$color }
            }
            func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "") }
        }
        struct Described: AppIntent {
            static let title: LocalizedStringResource = "Described"
            static let description = IntentDescription("Says what it does in a full sentence.")
            static var parameterSummary: some ParameterSummary {
                When(\.$flag, .equalTo, true) { Summary("On") } otherwise: { Summary("Off") }
            }
            @Parameter(title: "Flag", default: false)
            var flag: Bool
            func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "") }
        }
        struct Sync: AppIntent {
            static let title: LocalizedStringResource = "Sync"
            func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "") }
        }
        """#),
    ])

    static func candidate(_ name: String) throws -> Candidate {
        try #require(report.candidates.first { $0.id.hasSuffix("#" + name) })
    }

    @Test func aDocCommentGivesTheDescriptionAndEachInputsNote() throws {
        let hours = try Self.candidate("Store.hours(on:since:)")
        let text = Descriptions.text(for: hours)
        // The first paragraph and what is returned. Later paragraphs stay out.
        #expect(text.description == "Hours logged on a project, rounded to a quarter hour. Returns the total in hours.")
        #expect(text.parameters == ["project": "The project's exact name.", "day": "hours since day. Default: 7."])
        #expect(text.thin == nil && hours.thinDescription == nil)

        let find = Descriptions.text(for: try Self.candidate("Store.find(_:limit:)"))
        #expect(find.description == "Finds entries.")
        #expect(find.parameters == ["text": "Words to look for.", "limit": "The most entries to return."])
    }

    @Test func anIntentGivesItsDescriptionTitlesAndSummary() throws {
        let file = try Self.candidate("FileTask")
        let text = Descriptions.text(for: file)
        // No IntentDescription: the title, then the summary with the parameter names in it.
        #expect(file.appIntent?.summary == "File {name} under {tag}")
        #expect(text.description == "File a task. File name under tag.")
        #expect(text.parameters == [
            "name": "Task name. What the task is called.",
            "color": "One of the values the app offers.",
            "copies": "Default: 1.",
        ])
        let copies = try #require(file.appIntent?.parameters.first { $0.name == "copies" })
        #expect(copies.minimum == 1 && copies.maximum == 5)
        #expect(file.appIntent?.parameters.first { $0.name == "color" }?.optionsProvider == "Options()")

        // An IntentDescription wins, and a summary chosen at run time is not guessed at.
        let described = try Self.candidate("Described")
        #expect(described.appIntent?.summary == nil)
        #expect(Descriptions.text(for: described).description == "Says what it does in a full sentence.")
    }

    @Test func anEntityWithAStringQueryIsMarkedAsSearchable() throws {
        let inputs = try Self.candidate("FileTask").binding.inputs
        #expect(inputs.first { $0.name == "tag" }?.textSearch == true)
        #expect(inputs.first { $0.name == "plain" }?.textSearch == nil)
    }

    @Test func aThinDescriptionIsFlaggedWithItsReason() throws {
        #expect(try Self.candidate("Store.total()").thinDescription == "no doc comment: a model would see only the name `total`")
        #expect(try Self.candidate("Store.sum()").thinDescription
            == "the description is one word (\"Totals.\"), which does not say when to call it")
        #expect(try Self.candidate("Sync").thinDescription == "the description is one word (\"Sync\"), which does not say when to call it")
        #expect(try Self.candidate("FileTask").thinDescription == nil)

        let printed = ReportRenderer.table(Self.report)
        #expect(printed.contains("           describe   no doc comment: a model would see only the name `total`\n"
            + "                      ergon add would use: Total, on store. Returns a whole number.\n"
            + "                      fix: add a /// comment that says what it returns and when to call it, or pass --describe to ergon add"))
    }

    /// A thin candidate gets a description made of what its declaration shows and no more.
    @Test func aThinCandidateGetsAProposalFromItsDeclaration() throws {
        #expect(try Self.candidate("Shelf.items(matching:newest:)").proposedDescription
            == "Items matching text newest, on shelf. Takes text (text), newest (true or false, optional). "
            + "Returns a list of texts. Shelf: Keeps what was copied.")
        #expect(try Self.candidate("Shelf.count").proposedDescription
            == "Shelf's count. Returns a whole number. Shelf: Keeps what was copied.")
        #expect(try Self.candidate("Shelf.clear()").proposedDescription
            == "Clear, on shelf. Returns nothing. Shelf: Keeps what was copied.")
        // Text the source has, however short, is kept in front.
        #expect(try Self.candidate("Store.sum()").proposedDescription == "Totals. Returns a whole number.")
        #expect(try Self.candidate("Sync").proposedDescription == "Sync. Returns text.")
        // A candidate that is not thin gets none.
        #expect(try Self.candidate("Store.hours(on:since:)").proposedDescription == nil)

        let printed = ReportRenderer.table(Self.report)
        #expect(printed.contains("                      ergon add would use: Clear, on shelf. Returns nothing. Shelf: Keeps what was copied.\n"))
    }

    @Test func aThinDescriptionCountsAgainstACandidateInTheRanking() throws {
        let thin = Relevance.rank(try Self.candidate("Store.total()"))
        let described = Relevance.rank(try Self.candidate("Store.hours(on:since:)"))
        #expect(thin.doubts.contains("thin description") && !described.doubts.contains("thin description"))
        #expect(described.score > thin.score)
    }
}
