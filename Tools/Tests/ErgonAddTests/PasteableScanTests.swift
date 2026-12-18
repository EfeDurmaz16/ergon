import ErgonAdd
import ErgonScan
import Foundation
import Testing

/// `ergon scan` prints one `ergon add` line under every candidate it calls bindable. A developer
/// pastes it, so `ergon add` has to accept every one of them with exactly the flags printed.
@Suite("Scan lines paste into add")
struct PasteableScanTests {
    static var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures") }

    /// Plans the binding for every bindable candidate of the app at `source`, each on its own,
    /// from the flags scan printed. Nothing is written to the copy.
    static func refusals(_ source: URL) throws -> (bindable: Int, live: Int, refused: [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-paste-\(UUID().uuidString)/\(source.lastPathComponent)")
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try FileManager.default.copyItem(at: source, to: root)
        let workspace = try Workspace(root: root.path)
        let candidates = try ErgonScanner.scan(root: root.path).candidates.filter { $0.binding.status == .bindable }
        var refused: [String] = []
        var live = 0
        for candidate in candidates {
            let flags = ReportRenderer.addArguments(candidate)
            var request = AddRequest(candidateID: candidate.id, effect: flags.contains("--write") ? .write : .read,
                                     ergonPath: TypeCoverageTests.checkout.path)
            if let at = flags.firstIndex(of: "--receiver") {
                request.receiver = flags[at + 1]
                live += 1
            }
            do {
                let manifest = try workspace.add(request)
                _ = try workspace.plan(manifest)
            } catch {
                refused.append("\(ReportRenderer.addCommand(candidate)): \(error)")
            }
        }
        return (candidates.count, live, refused)
    }

    @Test func everyBindableCandidateOfTheCoverageAppIsAccepted() throws {
        let result = try Self.refusals(Self.fixtures.appendingPathComponent("Coverage"))
        #expect(result.bindable >= TypeCoverageTests.candidates.count)
        #expect(result.refused == [])
    }

    /// The live fixture has members of documents, windows, views and models, which need `--receiver`.
    @Test func everyBindableCandidateOfTheLiveAppIsAccepted() throws {
        let result = try Self.refusals(Self.fixtures.appendingPathComponent("Live/Desk"))
        #expect(result.live > 0)
        #expect(result.refused == [])
    }

    @Test func aLiveReceiverPutsItsFlagOnTheLine() throws {
        let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Paper.swift", text: """
        import AppKit
        final class PaperView: NSTextView {
            func wordCount() -> Int { 0 }
        }
        final class Sheet: UIView {
            func title() -> String { "" }
        }
        struct Plain {
            func total() -> Int { 0 }
            func reset() {}
        }
        """)])
        func line(_ name: String) throws -> String {
            let found = try #require(report.candidates.first { $0.id.contains(name) })
            return ReportRenderer.addCommand(found)
        }
        #expect(try line("wordCount") == "ergon add 'Sources/App/Paper.swift#PaperView.wordCount()' --read --receiver current")
        // Ergon finds AppKit objects itself. A UIKit one needs the app's own hook.
        #expect(try line("Sheet.title") == "ergon add 'Sources/App/Paper.swift#Sheet.title()' --read --receiver hook")
        #expect(try line("Plain.total") == "ergon add 'Sources/App/Paper.swift#Plain.total()' --read")
        // A hint that it changes something suggests the effect that asks first.
        #expect(try line("Plain.reset") == "ergon add 'Sources/App/Paper.swift#Plain.reset()' --write")
        #expect(ReportRenderer.table(report).contains("           add        ergon add 'Sources/App/Paper.swift#PaperView.wordCount()' --read --receiver current"))
    }
}
