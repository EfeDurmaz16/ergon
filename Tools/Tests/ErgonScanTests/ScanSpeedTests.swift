import Foundation
import Testing
@testable import ErgonScan

/// Scan has to stay usable on a large app. Measured on CotEditor (644 files, 118,000 lines) in
/// a debug build: about 3 seconds and 100 MB. These tests hold the shape of that, not the
/// number: the work per line must not grow with the size of the project.
@Suite("Scan speed", .serialized)
struct ScanSpeedTests {
    /// A project of `files` files, about 110 lines each, with the things scan spends time on:
    /// types that refer to each other across files, extensions, documented members, App
    /// Intents, entities and members that are not bindable.
    static func project(files: Int) -> [SourceFile] {
        (0..<files).map { index in
            let next = (index + 1) % files
            var text = """
            import AppIntents
            import Foundation

            /// Model \(index) of the generated project.
            struct Model\(index): Codable, Sendable {
                var id: Int
                var title: String
                var tags: [String]
                var next: [Int]
            }

            enum Kind\(index): String, Codable { case first, second, third }

            final class Store\(index) {
                static let shared = Store\(index)()
                private var items: [Model\(index)] = []
                var count: Int { items.count }

            """
            for member in 0..<14 {
                text += """
                    /// Finds the items of store \(index) whose title has the text, pass \(member).
                    /// - Parameter text: The words to look for.
                    func find\(member)(_ text: String, kind: Kind\(index) = .first, limit: Int = 10) -> [Model\(index)] {
                        items.filter { $0.title.contains(text) }
                    }
                    func other\(member)(_ model: Model\(next), then block: () -> Void) -> Model\(next)? { nil }
                    private func hidden\(member)(_ value: Int) -> Int { value + \(member) }

                """
            }
            text += """
            }

            extension Store\(index) {
                func summary(of model: Model\(index)) -> String { model.title }
                mutating func never() {}
            }

            struct Entity\(index): AppEntity {
                static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Entity \(index)")
                static let defaultQuery = Query\(index)()
                var id: String
                var displayRepresentation: DisplayRepresentation { "\\(id)" }
            }

            struct Query\(index): EntityStringQuery {
                func entities(for identifiers: [String]) async throws -> [Entity\(index)] { [] }
                func entities(matching string: String) async throws -> [Entity\(index)] { [] }
            }

            struct Open\(index): AppIntent {
                static let title: LocalizedStringResource = "Open item \(index)"
                @Parameter(title: "Item")
                var item: Entity\(index)
                @Parameter(title: "Other")
                var other: Entity\(next)
                func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: item.id) }
            }

            """
            return SourceFile(path: "Sources/App/Group\(index % 20)/File\(index).swift", text: text)
        }
    }

    static func seconds(files: Int) -> (seconds: Double, candidates: Int) {
        let sources = project(files: files)
        var best = Double.infinity
        var count = 0
        // The best of two runs, so one slow moment on a shared machine does not decide it.
        for _ in 0..<2 {
            let start = ContinuousClock.now
            let report = ErgonScanner.scan(sources: sources)
            let elapsed = ContinuousClock.now - start
            count = report.candidates.count
            best = min(best, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        return (best, count)
    }

    static let small = seconds(files: 100)
    static let large = seconds(files: 400)

    /// Four times the files may take about four times as long. Ten times as long means some
    /// step looks at every other file or candidate for each one.
    @Test func timeGrowsWithTheProjectNotWithItsSquare() {
        let (small, large) = (Self.small, Self.large)
        #expect(large.candidates == small.candidates * 4)
        let ratio = large.seconds / max(small.seconds, 0.001)
        #expect(ratio < 8, "100 files took \(small.seconds) s and 400 files took \(large.seconds) s, \(ratio) times as long")
    }

    /// 400 files and 44,000 lines, a third of CotEditor, in well under the time a person waits
    /// for a command. The bound is loose on purpose: it catches a tenfold slowdown, not noise.
    @Test func aLargeProjectScansInSeconds() {
        let run = Self.large
        #expect(run.seconds < 30, "400 files took \(run.seconds) s")
        print("scan speed: 100 files \(Self.small.seconds) s, 400 files \(run.seconds) s, \(run.candidates) candidates")
    }
}
