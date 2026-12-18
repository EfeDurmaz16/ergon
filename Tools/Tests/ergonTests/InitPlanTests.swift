@testable import ErgonAdd
import ErgonScan
import Foundation
import Testing
@testable import ergon

@Suite("ergon init choices")
struct InitPlanTests {
    /// A small app: one member that writes a file, one that needs an object, two plain reads
    /// that share a name across types, and one read with inputs.
    private func scan() throws -> ScanReport {
        let root = FileManager.default.temporaryDirectory.appending(path: "ergon-init-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        import Foundation
        public enum Notes {
            public static func save(text: String) throws { try text.write(toFile: "/tmp/x", atomically: true, encoding: .utf8) }
            /// How many notes there are.
            public static func count() -> Int { 3 }
            public static func total(of first: Int, and second: Int) -> Int { first + second }
        }
        public enum Tags {
            public static func count() -> Int { 1 }
        }
        """.write(to: root.appending(path: "Notes.swift"), atomically: true, encoding: .utf8)
        return try ErgonScanner.scan(root: root.path, options: ScanOptions())
    }

    @Test func aPickIsANumberANameOrAnIdAndMayCarryArguments() throws {
        let report = try scan()
        let ranked = InitPlan.ranked(report, existing: [])
        try #require(ranked.count >= 4)

        #expect(try InitPlan.resolve("2", ranked: ranked, all: report.candidates).candidate == ranked[1])
        let total = try InitPlan.resolve(#"total={"first":2,"second":3}"#, ranked: ranked, all: report.candidates)
        #expect(total.candidate.id.hasSuffix("#Notes.total(of:and:)"))
        #expect(total.arguments == .object(["first": .integer(2), "second": .integer(3)]))
        #expect(try InitPlan.resolve(total.candidate.id, ranked: ranked, all: report.candidates).candidate == total.candidate)
        #expect(try InitPlan.resolve("Tags.count", ranked: ranked, all: report.candidates).candidate.id.hasSuffix("#Tags.count()"))

        // Two types have a count(): a guess would add the wrong one.
        #expect { try InitPlan.resolve("count", ranked: ranked, all: report.candidates) } throws: { "\($0)".contains("matches 2 candidates") }
        #expect { try InitPlan.resolve("99", ranked: ranked, all: report.candidates) } throws: { "\($0)".contains("the list has") }
        #expect { try InitPlan.resolve("nothingLikeIt", ranked: ranked, all: report.candidates) } throws: { "\($0)".contains("no candidate") }
        #expect { try InitPlan.resolve("total={oops", ranked: ranked, all: report.candidates) } throws: { "\($0)".contains("not valid JSON") }
    }

    @Test func unattendedNeverTakesACandidateThatShowsAWrite() throws {
        let report = try scan()
        let ranked = InitPlan.ranked(report, existing: [])
        let save = try #require(ranked.first { $0.id.hasSuffix("#Notes.save(text:)") })
        try #require(!save.effectHints.isEmpty)
        let tries = InitPlan.unattended(ranked)
        #expect(!tries.isEmpty && tries.count <= InitPlan.unattendedTries)
        #expect(tries.allSatisfy { $0.effectHints.isEmpty })
        // No inputs is the easiest first call, so it comes before the read with two.
        #expect(tries.first?.binding.inputs.isEmpty == true)
        // What is already a tool is not offered again.
        #expect(!InitPlan.ranked(report, existing: [ranked[0].id]).contains(ranked[0]))
    }

    @Test func theFirstCallUsesGivenArgumentsElseAnExamplePerInput() throws {
        let report = try scan()
        let total = try #require(report.candidates.first { $0.id.hasSuffix("#Notes.total(of:and:)") })
        #expect(InitPlan.firstArguments(nil, candidate: total) == .object(["first": .integer(1), "second": .integer(1)]))
        let given = InitPick(candidate: total, arguments: .object(["first": .integer(7), "second": .integer(8)]))
        #expect(InitPlan.firstArguments(given, candidate: total) == given.arguments)
        #expect(InitPlan.firstArguments(nil, candidate: nil) == nil)
    }

    @Test func unattendedTriesAnAnswerThatChangesPerRunLast() throws {
        // What cost a second build on Timesheet: `defaultURL` (a path in the home folder) was tried before `projects()`.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-init-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        import Foundation
        public struct Sheet {
            public static var defaultURL: URL { URL(fileURLWithPath: NSHomeDirectory()) }
            public func projects() -> [String] { [] }
        }
        """.write(to: folder.appendingPathComponent("Sheet.swift"), atomically: true, encoding: .utf8)
        let report = try ErgonScanner.scan(root: folder.path, options: ScanOptions())
        let tries = InitPlan.unattended(InitPlan.ranked(report, existing: []))
        #expect(tries.map(\.signature.name).first == "projects")
        #expect(tries.last.map(InitPlan.likelyUnstable) == true)
    }
}
