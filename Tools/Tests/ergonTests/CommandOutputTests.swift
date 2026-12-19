@testable import ErgonAdd
import ErgonScan
import Foundation
import Testing
@testable import ergon

@Suite("Command output")
struct CommandOutputTests {
    private let commands = ["scan", "add", "remove", "generate", "list", "build", "call", "verify", "log", "catalog", "doctor",
                            "connect", "bundle", "ci", "upgrade", "describe"]

    /// `--limit` is a list option for other commands, so the parser files it under lists. `ergon
    /// log --limit 2` read it from the single values and showed every row.
    @Test func theLogCommandReadsItsLimit() {
        let options = parse(["Notes", "--limit", "2"], flags: [], values: ["--limit"])
        #expect(logLimitText(options) == "2")
    }

    @Test func everyCommandHasItsOwnHelpAndOnlyItsOwn() throws {
        for command in commands {
            let text = try #require(help(for: command), "\(command)")
            let synopsis = text.components(separatedBy: "\n").filter { $0.hasPrefix("  ergon ") }
            #expect(!synopsis.isEmpty, "\(command)")
            // Another command's line here means the cut ran into its neighbor.
            #expect(synopsis.allSatisfy { $0 == "  ergon \(command)" || $0.hasPrefix("  ergon \(command) ") }, "\(command)")
            // A synopsis without the paragraph that explains the flags is not help.
            #expect(text.contains("\n  \(command) "), "\(command) has no description")
            #expect(text.count < usage.count / 2, "\(command)")
        }
        #expect(help(for: "nope") == nil)
        #expect(help(for: "--version") == nil)
    }

    @Test func anIDFromAScanOfTheWorkspaceFolderWorksWithProject() {
        // `ergon scan` in Suite prints Mail/Mail/Inbox.swift#...; with --project Mail/Mail.xcodeproj the root is Suite/Mail.
        #expect(idUnderRoot("Mail/Mail/Inbox.swift#replies(in:)", root: "/w/Suite/Mail", here: "/w/Suite") == "Mail/Inbox.swift#replies(in:)")
        #expect(idUnderRoot("Mail/Inbox.swift#replies(in:)", root: "/w/Suite/Mail", here: "/w/Suite/Mail") == "Mail/Inbox.swift#replies(in:)")
        #expect(idUnderRoot("Chat/Chat/Mentions.swift#m()", root: "/w/Suite/Mail", here: "/w/Suite") == "Chat/Chat/Mentions.swift#m()")
    }

    @Test func scanShowsBindableCandidatesFirstAndCountsWhatItHides() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ergon-scanview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Six that cannot be bound come first in the file, then four that can.
        var source = "import Foundation\n"
        for index in 0..<6 { source += "func blocked\(index)(_ work: () -> Void) -> Int { \(index) }\n" }
        for index in 0..<4 { source += "func open\(index)(count: Int) -> Int { count + \(index) }\n" }
        try source.write(to: root.appending(path: "Things.swift"), atomically: true, encoding: .utf8)
        let report = try ErgonScanner.scan(root: root.path, options: ScanOptions())
        try #require(report.candidates.count == 10)
        try #require(report.candidates.filter { $0.binding.status == .bindable }.count == 4)

        let capped = ScanView(report, filter: nil, bindableOnly: false, cap: 5)
        #expect(capped.report.candidates.count == 5)
        #expect(capped.report.candidates.filter { $0.binding.status == .bindable }.count == 4)
        #expect(capped.notes == ["Showing 5 of 10. Hidden: 0 bindable, 5 not bindable. Narrow it with --filter <text> or --bindable, or pass --all."])

        let all = ScanView(report, filter: nil, bindableOnly: false, cap: nil)
        #expect(all.report == report && all.notes.isEmpty)

        let filtered = ScanView(report, filter: "OPEN", bindableOnly: true, cap: 3)
        #expect(filtered.report.candidates.map(\.id).allSatisfy { $0.contains("open") })
        #expect(filtered.report.candidates.count == 3)
        #expect(filtered.notes.count == 2 && filtered.notes[1].hasPrefix("Showing 3 of 4. Hidden: 1 bindable, 0 not bindable."))
    }

    @Test func aChangeIsSummedUpInOneLine() {
        let edited = FileChange(path: "Sources/App/App.swift", old: "a\nb\nc\n", new: "a\nB\nc\nd\n", note: "The entry moves.")
        #expect(changeSummary(edited) == "  changed  Sources/App/App.swift  +2 -1  The entry moves.")
        let created = FileChange(path: "ergon.json", old: nil, new: "{}\n")
        #expect(changeSummary(created) == "  new      ergon.json  +1 -0")
    }

    @Test func aCatalogNameUsesTheIdTheAppRegistersUnder() {
        // The same answers as CatalogEntry.id(for:) in the app's own library.
        #expect(catalogAppID("Timesheet") == "timesheet")
        #expect(catalogAppID("MyApp") == "my-app")
        #expect(catalogAppID("My_App") == "my-app")
        #expect(catalogAppID("9Lives") == "app-9-lives")
        #expect(catalogAppID(String(repeating: "a", count: 40)).count == 32)
    }
}
