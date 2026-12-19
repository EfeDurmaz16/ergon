import Foundation
import Testing

@testable import ErgonScan

/// A finding from the write-safety review of 2026-12-19, wrapped in `withKnownIssue` while it
/// stands. Remove the wrapper with the fix.
@Suite("Scan review findings")
struct ScanReviewFindings {
    /// A description goes to every AI client as text it trusts. Characters nobody can see in a
    /// doc comment (tag characters, direction overrides) must not ride along into it. `--about`
    /// and the approval prompt already filter these.
    @Test func aDescriptionFromADocCommentHasNoInvisibleCharacters() throws {
        let source = """
            struct Library {
                /// Lists the books.\u{E0049}\u{E0047}\u{202E}
                func books() -> [String] { [] }
            }
            """
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Library.swift", text: source)])
        let candidate = try #require(report.candidates.first { $0.id.contains("books") })
        let text = Descriptions.text(for: candidate).description ?? ""
        #expect(text.contains("Lists the books"))
        #expect(!text.unicodeScalars.contains { $0.properties.generalCategory == .format || $0.properties.generalCategory == .control })
        #expect(text == "Lists the books.")
    }

    /// The same filter covers input notes and the proposed description.
    @Test func inputNotesAndProposalsHaveNoInvisibleCharacters() throws {
        let source = """
            /// Shelves.\u{200B}\u{E0041}
            struct Library {
                /// Finds.
                /// - Parameter title: the title\u{202E}\u{E0058} to find.
                func find(title: String) -> [String] { [] }
                func count(of kind\u{200D}: String = "all") -> Int { 0 }
            }
            """
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Library.swift", text: source)])
        for candidate in report.candidates {
            let text = Descriptions.text(for: candidate)
            let all = [text.description ?? "", candidate.proposedDescription ?? "", Descriptions.proposal(for: candidate, ownerDoc: "Shelves.\u{200B}\u{E0041}")] + Array(text.parameters.values)
            for value in all {
                #expect(!value.unicodeScalars.contains { [.format, .control, .privateUse].contains($0.properties.generalCategory) }, "\(candidate.id): \(value)")
            }
        }
        let find = try #require(report.candidates.first { $0.id.contains("find") })
        #expect(Descriptions.text(for: find).parameters["title"] == "the title to find.")
    }

    /// A default that reads as a credential is not published as `Default: X`.
    @Test func aSecretLookingDefaultIsNotPublished() throws {
        let source = """
            struct Client {
                func fetch(page: Int = 1, order: String = "newest", token: String = "sk-test-12345", key: String = "a81f3c9d2e7b4f60",
                           host: String = "https://me:pw@example.com", auth: String = "Bearer abc") -> [String] { [] }
            }
            """
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Client.swift", text: source)])
        let notes = Descriptions.text(for: try #require(report.candidates.first)).parameters
        #expect(notes["page"] == "Default: 1.")
        #expect(notes["order"] == "Default: newest.")
        for name in ["token", "key", "host", "auth"] { #expect(notes[name] == nil, "\(name): \(notes[name] ?? "")") }
    }

    /// A long doc comment is cut where a sentence ends, never inside a word.
    @Test func aLongDescriptionEndsAtASentence() {
        let sentence = "Returns the entries for one project in the order they were logged. "
        let long = String(repeating: sentence, count: 6).trimmingCharacters(in: .whitespaces)
        let cut = Descriptions.shortened(long, to: 300)
        #expect(cut.count <= 300)
        #expect(cut.hasSuffix("logged."))
        let unbroken = Descriptions.shortened(String(repeating: "word ", count: 80), to: 300)
        #expect(unbroken.hasSuffix("word...") && unbroken.count <= 303)
        #expect(Descriptions.shortened("Short.", to: 300) == "Short.")
    }

    /// A client sees the argument label, the name the developer chose for callers.
    @Test func inputsAreNamedByTheirLabels() throws {
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Tiler.swift", text: """
        public struct Tiler {
            public init() {}
            public func place(placement name: String, on screen: Int = 0, _ quiet: Bool, upTo count: Int = 3, size: Int) -> String { name }
            public func pair(first a: Int, first b: Int) -> Int { a + b }
        }
        """)])
        let place = try #require(report.candidates.first { $0.qualifiedName == "Tiler.place" })
        #expect(place.binding.inputs.map(\.name) == ["placement", "screen", "quiet", "count", "size"])
        #expect(place.binding.inputs.map(\.swiftLabel) == ["placement", "on", nil, "upTo", "size"])
        #expect(place.binding.inputs.map(\.required) == [true, false, true, false, true])
        let pair = try #require(report.candidates.first { $0.qualifiedName == "Tiler.pair" })
        #expect(pair.binding.inputs.map(\.name) == ["first", "b"])
    }

    /// The quickstart's own check hook must not come back as a tool to add.
    @Test func ergonHooksAndTheGeneratedTypeAreNotCandidates() {
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/Timesheet/ErgonChecks.swift", text: """
        import ErgonMCP

        extension ErgonActions: ErgonCheckInvoiceTotal {
            static func checkInvoiceTotal(project: String, hourlyRate: Int) async throws {}
        }
        extension ErgonActions {
            static func helper(_ name: String) -> String { name }
        }
        extension Timesheet: ErgonReceiverTimesheet {
            static func ergonCurrent() -> Timesheet? { nil }
        }
        public struct Timesheet {
            public init() {}
            public func hours(on project: String) -> Int { 1 }
        }
        """)])
        #expect(report.candidates.map(\.qualifiedName) == ["Timesheet.hours"])
        #expect(report.limits.contains { $0.detail == "Ergon hook or generated type" && $0.count == 3 })
    }
}
