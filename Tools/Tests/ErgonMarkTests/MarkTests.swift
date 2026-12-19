import ErgonScan
import Testing

@testable import ErgonMark

@Suite struct MarkTests {
    private func find(_ sources: [String: String]) -> MarkedCandidates {
        let report = ErgonScanner.scan(sources: sources.map { SourceFile(path: $0.key, text: $0.value) }, root: "/fixture")
        return MarkedCandidates.find(in: report, files: Array(sources.keys)) { sources[$0] }
    }

    @Test func aMarkCarriesTheEffectAndTheOptionalNameAndDescription() throws {
        #expect(try Mark.parse("    // @ErgonAction(.read)").get() == Mark(effect: .read))
        #expect(
            try Mark.parse(#"//@ErgonAction( .write , name: "logWork", description: "Log \"time\", fast" )"#).get()
                == Mark(effect: .write, name: "logWork", description: #"Log "time", fast"#))
        #expect(
            try Mark.parse("// @ErgonAction(.write, strong: true, receiver: .current, context: .selection)").get()
                == Mark(effect: .write, strong: true, receiver: "current", context: "selection"))
        #expect(try Mark.parse("// @ErgonAction(.read, receiver: .hook)").get() == Mark(effect: .read, receiver: "hook"))
        #expect(try Mark.parse("// @ErgonAction(.read, acceptEffect: true)").get() == Mark(effect: .read, acceptEffect: true))
        #expect(
            try Mark.parse("// @ErgonAction(.write, receiver: .current, showChanges: true)").get()
                == Mark(effect: .write, receiver: "current", showChanges: true))
        #expect(try Mark.parse("// @ErgonAction(.write, showChanges: false)").get().showChanges == false)
    }

    @Test(arguments: [
        "// @ErgonAction", "// @ErgonAction()", "// @ErgonAction(read)", "// @ErgonAction(.read, .write)",
        #"// @ErgonAction(.read, name: "a\(b)")"#, #"// @ErgonAction(.read, name: "")"#,
        #"// @ErgonAction(.read, title: "x")"#, "// @ErgonAction(.read, strong: true)", "// @ErgonAction(.read, context: .selection)",
        "// @ErgonAction(.write, strong: yes)", "// @ErgonAction(.read, showChanges: true)", "// @ErgonAction(.write, showChanges: maybe)", "// @ErgonAction(.write, acceptEffect: true)", "// @ErgonAction(.read, acceptEffect: false)", "// @ErgonAction(.write, receiver: .front)", "// @ErgonAction(.write, strong: true, strong: false)", "// @ErgonAction(.read) and more", #"// @ErgonAction(.read name: "x")"#,
    ])
    func aMarkThatDoesNotSayExactlyWhatItMeansIsRefused(line: String) {
        #expect(throws: Mark.Failure.self) { try Mark.parse(line).get() }
    }

    @Test func proseAndLookalikesAreNotMarks() {
        #expect(!Mark.isMark("/// @ErgonAction(.read)"))
        #expect(!Mark.isMark("// see @ErgonAction(.read) in the docs"))
        #expect(!Mark.isMark("// @ErgonActions(.read)"))
        #expect(!Mark.isMark(#"let text = "// @ErgonAction(.read)""#))
    }

    @Test func aMarkBelongsToTheDeclarationRightBelowItThroughAttributesAndComments() {
        let found = find([
            "Sources/App/Sheet.swift": """
                struct Sheet {
                    // @ErgonAction(.read)
                    /// Hours on a project.
                    @MainActor
                    func hoursLogged(on project: String) -> Double { 0 }

                    func unmarked() -> Int { 1 }

                    // @ErgonAction(.write, name: "logWork")
                    func log(hours: Double, on project: String) throws {}
                }
                """
        ])
        #expect(found.problems == [])
        #expect(found.matches.map(\.candidate.qualifiedName) == ["Sheet.hoursLogged", "Sheet.log"])
        #expect(found.matches.map(\.mark) == [Mark(effect: .read), Mark(effect: .write, name: "logWork")])
    }

    @Test func aMarkThatWouldBeLostIsAProblemNotASilence() {
        let found = find([
            "A.swift": """
                // @ErgonAction(.read)

                func gap() -> Int { 1 }

                // @ErgonAction(.read)
                let constant = 1

                // @ErgonAction(reads)
                func typo() -> Int { 1 }

                // @ErgonAction(.read)
                // @ErgonAction(.write)
                func twice() -> Int { 1 }
                """,
            "NoCandidates.swift": "// @ErgonAction(.read)\nimport Foundation\n",
        ])
        #expect(found.matches.isEmpty)
        #expect(found.problems.map(\.file) == ["A.swift", "A.swift", "A.swift", "A.swift", "NoCandidates.swift"])
        #expect(found.problems.map(\.line) == [1, 5, 8, 12, 1])
    }

    @Test func twoMarksCannotAskForTheSameToolName() {
        let found = find([
            "A.swift": """
                // @ErgonAction(.read, name: "total")
                func a() -> Int { 1 }
                // @ErgonAction(.read, name: "total")
                func b() -> Int { 2 }
                """
        ])
        #expect(found.problems.map(\.line) == [3])
    }
}
