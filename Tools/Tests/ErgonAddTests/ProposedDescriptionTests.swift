import ErgonScan
import Foundation
import Testing
@testable import ErgonAdd

/// `ergon add` on a candidate with no text of its own stores a description built from the
/// declaration, and the developer's own text always wins.
@Suite("Proposed descriptions")
struct ProposedDescriptionTests {
    static let id = "Sources/Coverage/Library.swift#Library.host(of:)"

    static func copy() throws -> URL {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Coverage")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-describe-\(UUID().uuidString)/Coverage")
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: root)
        return root
    }

    @Test func theProposalIsStoredAndTheSourceIsNotTouched() throws {
        let root = try Self.copy()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let library = root.appendingPathComponent("Sources/Coverage/Library.swift")
        let before = try String(contentsOf: library, encoding: .utf8)
        let workspace = try Workspace(root: root.path)
        let text = "Host of url, on library. Takes url (a URL). Returns text."

        let (manifest, proposed) = try workspace.addReporting(AddRequest(candidateID: Self.id, effect: .read, ergonPath: TypeCoverageTests.checkout.path))
        #expect(proposed == text)
        #expect(manifest.actions.first { $0.id == Self.id }?.description == text)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        #expect(try String(contentsOf: library, encoding: .utf8) == before)
        let generated = try String(contentsOf: root.appendingPathComponent("Sources/Coverage/ErgonActions.generated.swift"), encoding: .utf8)
        #expect(generated.contains("\"host\", description: \"\(text)\","))

        // The developer's text replaces it, is not reported as proposed, and then stays.
        var own = AddRequest(candidateID: Self.id, effect: .read)
        own.description = "The host name of a link, for grouping links by site."
        let (written, none) = try workspace.addReporting(own)
        #expect(none == nil && written.actions.first { $0.id == Self.id }?.description == own.description)
        try workspace.apply(try workspace.plan(written), manifest: written)
        let (kept, again) = try workspace.addReporting(AddRequest(candidateID: Self.id, effect: .read))
        #expect(again == nil && kept.actions.first { $0.id == Self.id }?.description == own.description)
    }

    /// A documented candidate keeps its doc comment and nothing is proposed.
    @Test func aDocumentedCandidateIsLeftAlone() throws {
        let root = try Self.copy()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let workspace = try Workspace(root: root.path)
        let id = "Sources/Coverage/Library.swift#Library.numbers(upTo:)"
        let (manifest, proposed) = try workspace.addReporting(AddRequest(candidateID: id, effect: .read, ergonPath: TypeCoverageTests.checkout.path))
        #expect(proposed == nil)
        #expect(manifest.actions.first { $0.id == id }?.description == "More items than one call should return.")
    }
}
