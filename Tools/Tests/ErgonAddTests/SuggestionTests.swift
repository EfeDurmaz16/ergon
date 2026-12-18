import ErgonAdd
import ErgonScan
import ErgonVerify
import Foundation
import Testing

/// For the common reasons a candidate is not bindable, `ergon scan` prints Swift to paste. These
/// tests paste it into a copy of the Coverage app, check that scan then binds the wrapper, and
/// build the app and call the new tools.
@Suite("Pasted suggestions")
struct SuggestionTests {
    /// One declaration per pattern. None of them is bindable as written.
    static let source = """
    import Foundation

    struct Ledger {
        static let shared = Ledger()
        private func secretTotal(for project: String, rate: Int = 2) -> Int { project.count * rate }
        private static func version() -> String { "v1" }
        fileprivate var hidden: Int { 7 }
        private func risky(_ value: Int) async throws -> Int { value + 1 }
    }

    private func topSecret(_ value: Int) -> Int { value * 2 }

    final class Vault: Sendable {
        static let live = Vault(code: 41)
        let code: Int
        init(code: Int) { self.code = code }
        func next() -> Int { code + 1 }
    }

    struct Tally: Codable {
        var count: Int
        mutating func add(_ amount: Int, twice: Bool) { count += twice ? amount * 2 : amount }
    }
    """

    static let file = "Sources/Coverage/Hidden.swift"

    static func copy() throws -> URL {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Coverage")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-suggest-\(UUID().uuidString)/Coverage")
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: root)
        try source.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        return root
    }

    @Test func eachPatternPrintsSwiftToPaste() throws {
        let report = ErgonScanner.scan(sources: [SourceFile(path: Self.file, text: Self.source)])
        func suggestion(_ name: String, _ code: BindingIssue.Code) throws -> String {
            let candidate = try #require(report.candidates.first { $0.qualifiedName == name })
            #expect(candidate.binding.status == .notBindable)
            return try #require(candidate.binding.issues.first { $0.code == code }?.suggestion)
        }
        #expect(try suggestion("Ledger.secretTotal", .privateAccess) == """
        // In Sources/Coverage/Hidden.swift: an internal door to the private `secretTotal`.
        extension Ledger {
            func ergonSecretTotal(for project: String, rate: Int = 2) -> Int { secretTotal(for: project, rate: rate) }
        }
        """)
        #expect(try suggestion("Ledger.version", .privateAccess).contains("    static func ergonVersion() -> String { version() }"))
        #expect(try suggestion("Ledger.hidden", .privateAccess).contains("    var ergonHidden: Int { hidden }"))
        #expect(try suggestion("Ledger.risky", .privateAccess).contains("    func ergonRisky(_ value: Int) async throws -> Int { try await risky(value) }"))
        #expect(try suggestion("topSecret", .privateAccess).hasSuffix("\nfunc ergonTopSecret(_ value: Int) -> Int { topSecret(value) }"))
        #expect(try suggestion("Vault.next", .needsReceiver) == """
        // Anywhere in the app: tells Ergon which Vault to call.
        extension Vault {
            /// The Vault that tools act on.
            static func current() -> Vault { <#the Vault your app already holds#> }
        }
        """)
        #expect(try suggestion("Tally.add", .mutatingMember) == """
        // Anywhere in the app: the same change on a copy, returned as the result.
        extension Tally {
            func ergonAdd(_ amount: Int, twice: Bool) -> Tally {
                var copy = self
                copy.add(amount, twice: twice)
                return copy
            }
        }
        """)
        // The table prints it under the fix line.
        #expect(ReportRenderer.table(report).contains("                      paste:\n                        // In Sources/Coverage/Hidden.swift"))
    }

    /// Pastes every suggestion, fills the one placeholder, and proves the result: scan binds the
    /// wrappers, the app builds, and the tools answer.
    @Test(.timeLimit(.minutes(15))) func thePastedSwiftCompilesAndBinds() async throws {
        TypeCoverageTests.isolateAppData()
        let root = try Self.copy()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let before = try ErgonScanner.scan(root: root.path)
        var pasted: [String] = []
        for candidate in before.candidates where candidate.file == Self.file {
            for issue in candidate.binding.issues {
                if let suggestion = issue.suggestion, !pasted.contains(suggestion) { pasted.append(suggestion) }
            }
        }
        #expect(pasted.count == 7)
        let filled = pasted.joined(separator: "\n\n").replacingOccurrences(of: "<#the Vault your app already holds#>", with: "Vault.live")
        #expect(!filled.contains("<#"))
        try (Self.source + "\n\n" + filled + "\n").write(to: root.appendingPathComponent(Self.file), atomically: true, encoding: .utf8)

        let after = try ErgonScanner.scan(root: root.path)
        let wanted = ["Ledger.ergonSecretTotal", "Ledger.ergonVersion", "Ledger.ergonHidden", "Ledger.ergonRisky",
                      "ergonTopSecret", "Vault.next", "Tally.ergonAdd"]
        let workspace = try Workspace(root: root.path)
        for name in wanted {
            let candidate = try #require(after.candidates.first { $0.qualifiedName == name })
            #expect(candidate.binding.status == .bindable, "\(name): \(candidate.binding.issues.map(\.message))")
            let manifest = try workspace.add(AddRequest(candidateID: candidate.id, effect: .read, ergonPath: TypeCoverageTests.checkout.path))
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }

        let scratch = TypeCoverageTests.checkout.appendingPathComponent("Tools/.build/suggestions").path
        let build = try TypeCoverageTests.run("/usr/bin/env", ["swift", "build", "--package-path", root.path, "--scratch-path", scratch])
        try #require(build.status == 0, "The app with the pasted Swift did not build:\n\(build.output.split(separator: "\n").filter { $0.contains("error") }.prefix(12).joined(separator: "\n"))")
        let binary = scratch + "/debug/Coverage"
        for (tool, arguments, expected) in [
            ("ergonSecretTotal", #"{"project":"Acme"}"#, "8"), ("ergonVersion", "{}", #""v1""#), ("ergonHidden", "{}", "7"),
            ("ergonRisky", #"{"value":1}"#, "2"), ("ergonTopSecret", #"{"value":4}"#, "8"), ("next", "{}", "42"),
            ("ergonAdd", #"{"self":{"count":1},"amount":2,"twice":true}"#, #"{"count":5}"#),
        ] {
            let result = try await callDirect(command: [binary, "mcp"], tool: tool, arguments: try JSON.parse(arguments))
            #expect(result.failure == nil, "\(tool): \(result.failure?.message ?? "")")
            if let value = result.value {
                let mismatch = compareJSON(expected: try JSON.parse(expected), actual: value)
                #expect(mismatch == nil, "\(tool) \(arguments): \(mismatch?.description ?? "")")
            } else {
                Issue.record("\(tool) returned no value")
            }
        }
    }
}
