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
        withKnownIssue("Descriptions.clean only joins lines") {
            #expect(!text.unicodeScalars.contains { $0.properties.generalCategory == .format || $0.properties.generalCategory == .control })
        }
    }
}
