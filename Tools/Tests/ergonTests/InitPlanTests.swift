@testable import ErgonAdd
import ErgonMark
import ErgonScan
import ErgonVerify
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
        let tries = InitPlan.unattended(ranked) { _ in "" }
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
        let tries = InitPlan.unattended(InitPlan.ranked(report, existing: [])) { _ in "" }
        #expect(tries.map(\.signature.name).first == "projects")
        #expect(tries.last.map(InitPlan.likelyUnstable) == true)
    }

    @Test func writesOfferTheMarkedOnesFirstWithTheFlagsTheScanPrints() throws {
        // Sheaf: an AppKit document app whose text view has three writes on the selection.
        let sheaf = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Examples/Sheaf").path
        let report = try ErgonScanner.scan(root: sheaf, options: ScanOptions())
        let uppercase = try #require(report.candidates.first { $0.id.hasSuffix("#SheafTextView.uppercaseSelection(_:)") })
        let live = InitPlan.write(uppercase)
        // A member of a live view: Ergon finds the one in front, and the approval is pinned to its selection.
        #expect(live.flags == ["--write", "--receiver", "current", "--context", "selection"])
        #expect(live.request.effect == .write && live.request.receiver == "current" && live.request.context == "selection")
        #expect(InitPlan.approvalExplained(app: "Sheaf", write: live).contains { $0.hasPrefix("--context selection:") })
        // The mark's own choice wins over the default.
        #expect(InitPlan.write(uppercase, mark: Mark(effect: .write, context: "none")).context == "none")

        // The sample app: one marked write, no live object, so no receiver and no context.
        let folder = FileManager.default.temporaryDirectory.appending(path: "ergon-example-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try ExampleApp.create(in: folder)
        #expect(throws: ExampleError.self) { try ExampleApp.create(in: folder) }
        let pantry = try ErgonScanner.scan(root: folder, options: ScanOptions())
        let marks = MarkedCandidates.find(in: pantry, files: MarkedCandidates.swiftFiles(under: folder)) { try? String(contentsOfFile: folder + "/" + $0, encoding: .utf8) }
        #expect(marks.problems.isEmpty)
        let offered = InitPlan.writes(pantry, marks: marks.matches, existing: [])
        #expect(offered.map(\.candidate.signature.name) == ["add"])
        #expect(offered[0].mark != nil && offered[0].flags == ["--write"])
        #expect(InitPlan.writes(pantry, marks: marks.matches, existing: [offered[0].candidate.id]).isEmpty)
        // --yes picks a read of the sample, never its write.
        #expect(InitPlan.unattended(InitPlan.ranked(pantry, existing: [])) { try? String(contentsOfFile: folder + "/" + $0, encoding: .utf8) }.map(\.signature.name).first == "items")
    }

    /// Found on a real window manager: --yes picked a function that moves windows as its first read.
    @Test func unattendedLeavesAloneWhatReachesPastTheAppsOwnData() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-init-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try """
        import AppKit
        public struct Layout {
            public static func frontWindowTitle() -> String { AXUIElementCreateSystemWide(); return "" }
        }
        """.write(to: folder.appendingPathComponent("Layout.swift"), atomically: true, encoding: .utf8)
        try """
        public final class WindowManager {
            public init() {}
            public func count() -> Int { 0 }
        }
        public struct Notes {
            public static func titles() -> [String] { [] }
            public static func icon() -> NSImage? { nil }
        }
        """.write(to: folder.appendingPathComponent("Plain.swift"), atomically: true, encoding: .utf8)
        let report = try ErgonScanner.scan(root: folder.path, options: ScanOptions())
        let ranked = InitPlan.ranked(report, existing: [])
        func read(_ file: String) -> String? { try? String(contentsOfFile: folder.path + "/" + file, encoding: .utf8) }
        func named(_ name: String) throws -> Candidate { try #require(report.candidates.first { $0.signature.name == name }) }

        #expect(InitPlan.unattended(ranked, source: read).map(\.signature.name) == ["titles"])
        // The scan's own hints name it now; with a scan that had none, the file's words did. Either way it is blocked.
        #expect(try InitPlan.unattendedBlock(named("frontWindowTitle"), source: read("Layout.swift")) != nil)
        var unhinted = try named("frontWindowTitle")
        unhinted.effectHints = []
        #expect(InitPlan.unattendedBlock(unhinted, source: read("Layout.swift")) == "its file uses AXUIElement")
        #expect(try InitPlan.unattendedBlock(named("count"), source: read("Plain.swift"))?.contains("WindowManager") == true)
        #expect(try InitPlan.unattendedBlock(named("titles"), source: nil) == "its source file could not be read")
        // Whoever picked it, init does not make a new manager to call a function on.
        // The scan no longer offers to create a manager at all; where it does, init refuses the call.
        let count = try named("count")
        #expect(count.binding.status != .bindable || InitPlan.firstCallBlock(count) == "it would make a new WindowManager to call it on")
        var created = count
        created.binding.receiver.strategies = [.defaultInit]
        #expect(InitPlan.firstCallBlock(created) == "it would make a new WindowManager to call it on")
        #expect(try InitPlan.firstCallBlock(named("titles")) == nil)
        // With only such candidates there is nothing for --yes to pick.
        let risky = ranked.filter { $0.signature.name != "titles" }
        #expect(!risky.isEmpty && InitPlan.unattended(risky, source: read).isEmpty)
    }

    @Test func aBuildLogIsShownAsItsErrorsNotItsThousandsOfLines() {
        let noise = (1...3000).map { "CompileSwift normal arm64 /p/File\($0).swift" }
        let error = "/p/Sources/App/Notes.swift:12:5: error: cannot find 'ErgonReceiverNotes' in scope"
        let log = (noise + [error, "/p/x.swift:1:1: warning: unused", error, "** BUILD FAILED **"]).joined(separator: "\n")
        let failed = BuildSummary.lines(log: log, status: 65, seconds: 41)
        #expect(failed == ["The build failed after 41 s (status 65), 3004 log lines.", error, "** BUILD FAILED **"])
        #expect(BuildSummary.lines(log: log, status: 0, seconds: 41) == ["Built in 41 s, 1 warning line(s) in the log."])
        // No line marked as an error: the end of the log is what there is to go on.
        #expect(BuildSummary.lines(log: noise.joined(separator: "\n"), status: 1, seconds: 2).count == 1 + BuildSummary.shown)
    }

    /// `remove --all` plans before its y/N question. A file saved while it waits is not overwritten.
    @Test func aFileThatChangedAfterThePlanStopsTheRemoval() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "one".write(to: folder.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        let changes = [FileChange(path: "a.swift", old: "one", new: "two", note: nil), FileChange(path: "new.swift", old: nil, new: "y", note: nil)]
        #expect(changedSincePlanned(changes, root: folder.path).isEmpty)
        try "edited by hand".write(to: folder.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        try "appeared".write(to: folder.appendingPathComponent("new.swift"), atomically: true, encoding: .utf8)
        #expect(changedSincePlanned(changes, root: folder.path) == ["a.swift", "new.swift"])
    }

    /// `verify --live` must not take a closed app's fallback answer for the app's own.
    @Test func aClosedAppIsToldApartFromAnOpenOne() throws {
        let folder = "/tmp/ergon-live-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder + "/ergon-\(getuid())", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let paths = LiveApp.socketPaths(app: "My App!", binary: "/x/MyApp", temporary: folder)
        // The name, then eight digits that stand for the executable, so another copy is not this app.
        #expect(paths == [folder + "/ergon-\(getuid())/MyApp-\(LiveSocketName.key(forExecutable: "/x/MyApp")).sock"])
        #expect(LiveSocketName.key(forExecutable: "/x/MyApp") == "01e42810")
        // The same rows as LiveSocketNameTests in the root package, which has the other copy of the rule.
        let rows = [
            ("Timesheet", "/Applications/Timesheet.app/Contents/MacOS/Timesheet", "Timesheet-2fe0fd0c.sock"),
            ("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "/x/Long", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA-f2e43c6f.sock"),
            ("Défteri 📓", "/Users/é/Défteri.app/Contents/MacOS/Défteri", "Dfteri-6d121e03.sock"),
            ("日本", "/x/n", "app-2636cb6e.sock"),
        ]
        for (name, executable, file) in rows { #expect(LiveSocketName.file(app: name, binary: executable) == file) }
        #expect(LiveSocketName.key(forExecutable: "/private/tmp") == "e9671acd" && LiveSocketName.key(forExecutable: "/tmp") == "e9671acd")
        #expect(LiveApp.socketPaths(app: "My App!", binary: "/y/MyApp", temporary: folder) != paths)
        #expect(!LiveApp.isListening(app: "My App!", binary: "/x/MyApp", temporary: folder))
        // A file with nobody listening behind it is a closed app.
        FileManager.default.createFile(atPath: paths[0], contents: nil)
        #expect(!LiveApp.isListening(app: "My App!", binary: "/x/MyApp", temporary: folder))
        try FileManager.default.removeItem(atPath: paths[0])

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in for (index, byte) in paths[0].utf8.enumerated() { buffer[index] = byte } }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        try #require(bound == 0 && listen(fd, 1) == 0)
        #expect(LiveApp.isListening(app: "My App!", binary: "/x/MyApp", temporary: folder))
        #expect(LiveApp.openCommand(binary: "/Apps/My App.app/Contents/MacOS/My App") == "open '/Apps/My App.app'")
    }

    /// A read marked needsApp goes to the open app, and is named as not checked when it is closed.
    @Test func readsThatNeedTheAppAreSplitOff() throws {
        let root = "/tmp/ergon-need-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(LiveNeed.tools(root: root).isEmpty)
        try #"{"actions":[{"name":"selected","needsApp":true},{"name":"items"},{"name":"old","needsApp":false},{"name":"title","receiver":{"type":"Doc"}},{"name":"none","receiver":null}]}"#
            .write(toFile: root + "/ergon.json", atomically: true, encoding: .utf8)
        let needing = LiveNeed.tools(root: root)
        #expect(needing == ["selected", "title"])
        let cases = ["items", "selected"].map { VerifyCase(tool: $0, arguments: [:], expected: 1) }
        let open = LiveNeed.split(cases, needing: needing, appIsOpen: true)
        #expect(open.closed.map(\.tool) == ["items"] && open.live.map(\.tool) == ["selected"] && open.notChecked.isEmpty)
        let closed = LiveNeed.split(cases, needing: needing, appIsOpen: false)
        #expect(closed.closed.map(\.tool) == ["items"] && closed.live.isEmpty && closed.notChecked.map(\.tool) == ["selected"])
        #expect(LiveNeed.notCheckedLine("selected", open: "open X.app").contains("app_not_running"))
        #expect(LiveNeed.initNote([], app: "Feeds", open: "open X.app") == nil)
        #expect(!LiveNeed.hasLiveServer([false, false], needing: []) && LiveNeed.hasLiveServer([false, true], needing: []))
        #expect(LiveNeed.hasLiveServer([false], needing: ["selected"]))
        #expect(LiveNeed.initNote(["selected"], app: "Feeds", open: "open X.app")
            == "1 tool was not checked (selected): it answers only from the running Feeds, and it is closed. Open it (open X.app), then run `ergon verify --live`.")
        #expect(LiveNeed.initNote(["a", "b"], app: "Feeds", open: "open X.app")?.hasPrefix("2 tools were not checked (a, b): they answer") == true)
        #expect(liveSocketBase(["ERGON_SOCKET_DIR": "/tmp/x"]) == "/tmp/x" && liveSocketBase(["ERGON_SOCKET_DIR": ""]) == NSTemporaryDirectory())
    }

    /// Init asks to allow the app itself, so register's "Not allowed yet, run catalog allow" is not shown beside "Allowed".
    @Test func initLeavesOutRegistersClosingHint() {
        let register = "Registered pantry in /c/\nitems\tread\nNot allowed yet. Review the tools above, then run `ergon catalog allow pantry`.\n"
        #expect(InitText.without(register, InitText.registerHint) == "Registered pantry in /c/\nitems\tread\n")
        #expect(InitText.without("a\nb\n", InitText.registerHint) == "a\nb\n")
    }

    /// Found in review: a read edited to save something ran in the open app after one warning.
    @Test func aReadThatNowLooksLikeAWriteIsNotRunInTheOpenApp() throws {
        let hint = try JSONDecoder().decode(EffectHint.self, from: Data(#"{"code":"fileSystemWrite","evidence":"write(to:)","line":3}"#.utf8))
        let finding = EffectGate.Finding(tool: "title", id: "Doc.swift#Doc.title()", hints: [hint])
        let refused = LiveGate.refused(["items", "title"], findings: [finding])
        #expect(refused.count == 1 && refused[0].hasPrefix("refused\ttitle\t") && refused[0].contains("--write"))
        #expect(LiveGate.refused(["items"], findings: []).isEmpty)
        // No scan, no proof that anything is a plain read.
        #expect(LiveGate.refused(["items", "title"], findings: nil).count == 2)
    }

    @Test func theProcessBehindTheSocketIsComparedAsAFile() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-same-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("App").path, link = folder.appendingPathComponent("Link").path
        FileManager.default.createFile(atPath: file, contents: Data())
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: file)
        #expect(LiveApp.isSameFile(link, file))
        #expect(!LiveApp.isSameFile("/Applications/App.app/Contents/MacOS/App", "/tmp/x/App"))
    }

    /// `ergon call --live` and `ergon verify --live` share one gate; each line is one reason nothing is called.
    @Test func theLiveGateStopsBeforeAnyCall() throws {
        let manifest = try JSONDecoder().decode(ErgonManifest.self, from: Data(#"""
        {"actions":[{"description":"d","effect":"write","id":"S/P.swift#Pantry.add(item:)","name":"add","snapshot":"sha256:1"},
          {"description":"d","effect":"read","id":"S/P.swift#Pantry.items()","name":"items","snapshot":"sha256:2"}],
         "app":"Pantry","clientName":"pantry","entry":{"appType":"PantryApp","file":"Sources/Pantry/PantryApp.swift","style":"attribute"},
         "ergon":{"path":"/e"},"target":{"kind":"swiftpm","name":"Pantry","path":"Sources/Pantry"},"version":1}
        """#.utf8))
        func block(_ tool: String, manifest: ErgonManifest? = manifest, findings: [EffectGate.Finding]? = [], open: Bool = true, other: String? = nil) -> String? {
            LiveGate.block([tool], manifest: manifest, needing: [], findings: findings, isListening: { _ in open },
                           otherBuild: { _ in other }, binary: "/b/Pantry", again: "ergon call --live \(tool)")
        }
        #expect(block("items") == nil)
        #expect(block("items", manifest: nil)?.contains("needs ergon.json") == true)
        #expect(block("add")?.contains("is a write") == true)
        #expect(block("secret")?.contains("not in ergon.json") == true)
        #expect(block("items", findings: nil)?.contains("could not be scanned") == true)
        #expect(block("items", open: false)?.hasPrefix("app_not_running") == true && block("items", open: false)?.contains("ergon call --live items") == true)
        #expect(block("items", other: "/Applications/Pantry")?.contains("/Applications/Pantry") == true)
        #expect(CallText.needsLive("sel", app: "Pantry", open: true, how: "x").contains("Pantry is open") )
        #expect(CallText.needsLive("sel", app: "Pantry", open: false, how: "swift run").contains("Open Pantry (swift run)"))
    }
}
