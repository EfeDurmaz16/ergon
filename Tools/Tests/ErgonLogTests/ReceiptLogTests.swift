import Foundation
import Testing
@testable import ErgonLog

/// `Fixtures/receipts.jsonl` was written by the real `ReceiptStore` through `ActionRuntime`
/// (see Tests/ErgonCoreTests/LogFixtureTests.swift in the root package): a read that ran, a read
/// that failed, an approved write (pending marker, then result), a denied write, and a pending
/// marker that never resolved. Arguments and results are kept in full and carry two secrets.
@Suite("Receipt log")
struct ReceiptLogTests {
    static let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    static let fixtureLog = fixtures.appending(path: "receipts.jsonl")
    static let fixtureHead = fixtures.appending(path: "receipts.jsonl.head")
    static let fixtureResults: [LogEntry.Result] = [.ran, .failed, .approved, .denied, .interrupted]

    @Test func readsAndVerifiesALogTheStoreWrote() throws {
        let report = try ReceiptLogReader.read(directory: Self.fixtures)
        #expect(report.files == [FileStatus(name: "receipts.jsonl", receipts: 6, chain: .verified, ignoredTornLine: false)])
        #expect(report.verified)
        #expect(report.entries.map { "\($0.tool) \($0.kind.rawValue) \($0.result.label)" } == [
            "lookupNote read ran", "lookupNote read failed", "saveNote write approved", "saveNote write denied",
            "saveNote write interrupted",
        ])
        #expect(report.entries.allSatisfy { $0.file == "receipts.jsonl" })
        // One call in the fixture came from a client that named itself.
        #expect(Set(report.entries.compactMap(\.client)) == ["Codex"])
        #expect(report.entries.contains { $0.client == nil })
        // The first read belonged to a client turn.
        #expect(report.entries.map(\.correlation) == ["turn-7", nil, nil, nil, nil])
    }

    /// The correlation id is outside the hash, so an `ergon log` that predates it verifies the
    /// chain. This one also checks that the id still determines the receipt's id.
    @Test func aCorrelationIdIsShownFilteredAndTiedToItsLine() throws {
        let report = try ReceiptLogReader.read(directory: Self.fixtures)
        #expect(report.entries.filter { LogFilter(correlation: "turn-7").matches($0) }.map(\.tool) == ["lookupNote"])
        #expect(report.entries.filter { LogFilter(correlation: "turn-8").matches($0) }.isEmpty)
        let table = LogRenderer.table(report, limit: nil, timeZone: .gmt)
        #expect(table.contains("TURN") && table.contains("turn-7"))
        #expect(try LogRenderer.json(report, limit: nil).contains(#""correlation" : "turn-7""#))

        let original = try String(contentsOf: Self.fixtureLog, encoding: .utf8)
        try withTemporaryDirectory { directory in
            try FileManager.default.copyItem(at: Self.fixtureHead, to: directory.appending(path: "receipts.jsonl.head"))
            for edited in [
                original.replacingOccurrences(of: #""id":"turn-7""#, with: #""id":"turn-8""#),
                original.replacing(#/"correlation":\{[^}]*\},/#, with: ""),
            ] {
                #expect(edited != original)
                try edited.write(to: directory.appending(path: "receipts.jsonl"), atomically: true, encoding: .utf8)
                #expect(try ReceiptLogReader.read(directory: directory).files.first?.chain
                    == .broken(line: 1, reason: "it was edited, its correlation id does not match its receipt id"))
            }
        }
    }

    /// Nobody answered in time: the store writes a denial with a fixed marker, and the report
    /// calls it expired, so "the person said no" and "nobody was there" read differently.
    @Test func aRequestNobodyAnsweredIsExpiredNotDenied() throws {
        try withTemporaryDirectory { directory in
            try writeLog([
                Spec("save", .denied, .denied, key: "a"),
                Spec("save", .denied, .failure("ergon:expired"), key: "b"),
            ], to: directory.appending(path: "receipts.jsonl"))
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.entries.map(\.result) == [.denied, .expired])
            let table = LogRenderer.table(report, limit: nil, timeZone: .gmt)
            #expect(table.contains("1 denied, 1 expired unanswered") && table.contains("expired"))
        }
    }

    /// The two lines are the ones ErgonCore writes, fixed in its ReceiptUndoTests too: an approved
    /// write that left an undo step, and the line for the person taking a write back.
    @Test func undoFieldsVerifyAndAreShown() throws {
        let registered = ##"{"argumentsJSON":"{}","decision":"approved","hash":"881bc61fa0d5e442f8522123945e2ad0247b9faa787e39fcc788fe941ebfafcb","id":"00000000-0000-4000-8000-000000000001","idempotencyKey":"k","intent":"","latencyMS":3,"outcome":{"success":{"_0":"done"}},"prevHash":"0000000000000000000000000000000000000000000000000000000000000000","timestamp":"2026-01-02T03:04:05Z","toolName":"rename","undo":"registered","undoName":"Rename Sheet"}"##
        let undone = ##"{"argumentsJSON":"{}","decision":"undone","hash":"64381b2669f52c399aaef3112bacbeae2f2927f9ee18322b87592eca9df29150","id":"00000000-0000-4000-8000-000000000001","idempotencyKey":"k","intent":"","latencyMS":3,"outcome":{"success":{"_0":"done"}},"prevHash":"0000000000000000000000000000000000000000000000000000000000000000","timestamp":"2026-01-02T03:04:05Z","toolName":"rename","undoOf":"00000000-0000-4000-8000-000000000002"}"##
        try withTemporaryDirectory { directory in
            try (registered + "\n").write(to: directory.appending(path: "receipts.jsonl"), atomically: true, encoding: .utf8)
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.verified && report.files.first?.chain == .verified)
            let entry = try #require(report.entries.first)
            #expect(entry.undo == "registered" && entry.undoName == "Rename Sheet" && entry.result == .approved)
            #expect(entry.id == UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
            let table = LogRenderer.table(report, limit: nil, timeZone: .gmt)
            #expect(table.contains("RESULT    UNDO          LATENCY") && table.contains("approved  Rename Sheet"), "\(table)")
            #expect(try LogRenderer.json(report, limit: nil).contains(#""undoName" : "Rename Sheet""#))
            // The fields are inside the hash: a changed one is seen.
            try (registered.replacingOccurrences(of: "Rename Sheet", with: "Delete Sheet") + "\n")
                .write(to: directory.appending(path: "receipts.jsonl"), atomically: true, encoding: .utf8)
            #expect(try !ReceiptLogReader.read(directory: directory).verified)
        }
        try withTemporaryDirectory { directory in
            try (undone + "\n").write(to: directory.appending(path: "receipts.jsonl"), atomically: true, encoding: .utf8)
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.verified)
            #expect(report.entries.first?.result == .undone)
            #expect(report.entries.first?.undoOf == UUID(uuidString: "00000000-0000-4000-8000-000000000002"))
        }
    }

    /// A log with no write that says anything about undo keeps the table it always had.
    @Test func theUndoColumnAppearsOnlyWhenAWriteSaysWhetherItCanBeUndone() {
        let time = Date(timeIntervalSince1970: 1_767_323_045)
        func table(_ undo: String?) -> String {
            LogRenderer.table(LogReport(directory: "/logs", files: [], entries: [
                LogEntry(time: time, tool: "a", kind: .read, result: .ran, latencyMS: 1, file: "receipts.jsonl"),
                LogEntry(time: time, tool: "b", kind: .write, result: .approved, latencyMS: 2, file: "receipts.jsonl", undo: undo, undoName: undo == "registered" ? "Edit\u{1B}[31m" : nil),
            ]), limit: nil, timeZone: .gmt)
        }
        #expect(!table(nil).contains("UNDO"))
        #expect(table("nothing").contains("UNDO") && table("nothing").contains("approved  no "))
        #expect(table("registered").contains("Edit?[31m") && !table("registered").contains("\u{1B}"))
    }

    @Test func theClientColumnAppearsOnlyWhenACallNamesItsClient() {
        let time = Date(timeIntervalSince1970: 1_767_323_045)
        let report = LogReport(
            directory: "/logs", files: [],
            entries: [
                LogEntry(time: time, tool: "a", kind: .read, result: .ran, latencyMS: 1, file: "receipts.jsonl"),
                LogEntry(time: time, tool: "b", kind: .read, result: .ran, latencyMS: 2, file: "receipts.jsonl", client: "Codex\u{1B}[31m"),
            ])
        let table = LogRenderer.table(report, limit: nil, timeZone: .gmt)
        #expect(table.hasPrefix("""
            2 calls by 1 client and unnamed callers, nothing changed. Last call 2026-01-02 03:04:05.

            TIME                 TOOL  CLIENT      KIND  RESULT  LATENCY
            2026-01-02 03:04:05  a     -           read  ran        1 ms
            2026-01-02 03:04:05  b     Codex?[31m  read  ran        2 ms
            """))
        var unnamed = report
        unnamed.entries.removeLast()
        #expect(!LogRenderer.table(unnamed, limit: nil, timeZone: .gmt).contains("CLIENT"))
    }

    @Test func aChangedByteOrDeletedLineBreaksTheChainThereAndKeepsTheLinesBefore() throws {
        let original = try Data(contentsOf: Self.fixtureLog)
        let lines = original.split(separator: 0x0A, omittingEmptySubsequences: false)
        let start = lines[0].count + 1 + lines[1].count + 1
        let line3 = start..<(start + lines[2].count)
        try withTemporaryDirectory { directory in
            try FileManager.default.copyItem(at: Self.fixtureHead, to: directory.appending(path: "receipts.jsonl.head"))
            for offset in line3 {
                var data = original
                data[offset] ^= 0x01
                try data.write(to: directory.appending(path: "receipts.jsonl"))
                let report = try ReceiptLogReader.read(directory: directory)
                let file = try #require(report.files.first)
                #expect(file.chain.brokenLine == 3, "byte \(offset - start) of line 3: \(file.chain)")
                #expect(file.receipts == 2 && report.entries.map(\.result) == [.ran, .failed], "byte \(offset - start)")
                #expect(!report.verified)
            }
            // A changed letter in the tool name still decodes, so the hash is what catches it.
            var renamed = original
            let name = try #require(original.range(of: Data("saveNote".utf8), in: line3))
            renamed[name.lowerBound] = UInt8(ascii: "S")
            try renamed.write(to: directory.appending(path: "receipts.jsonl"))
            #expect(try ReceiptLogReader.read(directory: directory).files.first?.chain
                == .broken(line: 3, reason: "it was edited, its hash does not match its contents"))

            // Every remaining line is intact on its own; only the link to the line before is wrong.
            var deleted = original
            deleted.removeSubrange(line3.lowerBound...line3.upperBound)
            try deleted.write(to: directory.appending(path: "receipts.jsonl"))
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files.first?.chain == .broken(line: 3, reason: "it does not link to line 2"))
            #expect(report.entries.map(\.result) == [.ran, .failed])
        }
    }

    @Test func anUnfinishedLastLineIsIgnored() throws {
        var data = try Data(contentsOf: Self.fixtureLog)
        data.append(data.prefix(40))
        try withTemporaryDirectory { directory in
            try data.write(to: directory.appending(path: "receipts.jsonl"))
            try FileManager.default.copyItem(at: Self.fixtureHead, to: directory.appending(path: "receipts.jsonl.head"))
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files == [FileStatus(name: "receipts.jsonl", receipts: 6, chain: .verified, ignoredTornLine: true)])
            #expect(report.entries.map(\.result) == Self.fixtureResults)
        }
    }

    @Test func aHeadThatDisagreesWithTheLogIsReported() throws {
        let original = try Data(contentsOf: Self.fixtureLog)
        let lines = original.split(separator: 0x0A)
        try withTemporaryDirectory { directory in
            let log = directory.appending(path: "receipts.jsonl")
            let head = directory.appending(path: "receipts.jsonl.head")
            // The last complete line was deleted; the head still counts six.
            try Data(lines.dropLast().map { $0 + [0x0A] }.joined()).write(to: log)
            try FileManager.default.copyItem(at: Self.fixtureHead, to: head)
            var report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files.first?.chain == .headMismatch(anchored: 6, found: 5))
            #expect(report.entries.map(\.result) == [.ran, .failed, .approved, .denied])
            #expect(LogRenderer.table(report, limit: nil, timeZone: .gmt).contains(
                "receipts.jsonl: 5 receipts, the head anchor counts 6 receipts but the log has 5: trailing receipts were deleted."))

            // The head names receipt 3 with a hash that is not receipt 3's.
            try original.write(to: log)
            try Data(#"{"count":3,"lastHash":"\#(String(repeating: "a", count: 64))"}"#.utf8).write(to: head)
            report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files.first?.chain == .headMismatch(anchored: 3, found: 6))
            #expect(report.entries.map(\.result) == Self.fixtureResults)
        }
    }

    @Test func summarizesEachDecisionAndOutcome() throws {
        try withTemporaryDirectory { directory in
            try writeLog([
                Spec("save", .approved, .pending, key: "k1"),
                Spec("save", .approved, .failure("boom"), key: "k1", latency: 7),
                // A retry after the failure reserved the key again and never finished.
                Spec("save", .approved, .pending, key: "k1"),
                Spec("tidy", .autoRun, .pending, key: "k2"),
                Spec("tidy", .autoRun, .success("ok"), key: "k2", latency: 3),
                Spec("tidy", .undone, .success("back")),
                Spec("tidy", .undone, .failure("stuck")),
                Spec("save", .refused, .failure("unresolved")),
                // A denial never resolves a pending marker, as in the store.
                Spec("send", .approved, .pending, key: "k3"),
                Spec("send", .denied, .denied, key: "k3"),
                Spec("peek", .autoRead, .success("x"), latency: 2),
            ], to: directory.appending(path: "receipts.jsonl"))
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files.first?.chain == .verified)
            #expect(report.entries.map { "\($0.tool) \($0.kind.rawValue) \($0.result.label) \($0.latencyMS)" } == [
                "save write failed 7", "save write interrupted 0", "tidy write ran 3", "tidy write undone 0",
                "tidy write failed 0", "save write not run 0", "send write interrupted 0", "send write denied 0",
                "peek read ran 2",
            ])
        }
    }

    @Test func mergesEveryLogInTheFolderByTime() throws {
        try withTemporaryDirectory { directory in
            try writeLog([
                Spec("a", .autoRead, .success("x"), at: 0),
                Spec("b", .autoRead, .success("x"), at: 10),
                // Resolves nothing in the other file: each server owns its own file.
                Spec("save", .approved, .success("x"), key: "k", at: 40),
            ], to: directory.appending(path: "receipts.jsonl"))
            try writeLog([
                Spec("c", .autoRead, .success("x"), at: 5),
                Spec("save", .approved, .pending, key: "k", at: 30),
            ], to: directory.appending(path: "receipts-42.jsonl"))
            try writeLog([Spec("d", .autoRead, .success("x"), at: 10)], to: directory.appending(path: "receipts-7.jsonl"))
            for noise in ["receipts.lock", "notes.txt", "receipts.jsonl.bak"] {
                try Data("not a log\n".utf8).write(to: directory.appending(path: noise))
            }
            try FileManager.default.createDirectory(at: directory.appending(path: "receipts-9.jsonl"),
                                                    withIntermediateDirectories: false)

            let report = try ReceiptLogReader.read(directory: directory)
            // No head files: that is fine, as for the store.
            #expect(report.files.map(\.name) == ["receipts.jsonl", "receipts-7.jsonl", "receipts-42.jsonl"])
            #expect(report.verified)
            #expect(report.entries.map { "\($0.tool) \($0.result.label) \($0.file)" } == [
                "a ran receipts.jsonl", "c ran receipts-42.jsonl", "b ran receipts.jsonl", "d ran receipts-7.jsonl",
                "save interrupted receipts-42.jsonl", "save approved receipts.jsonl",
            ])
        }
    }

    @Test func outputNeverHoldsArgumentsOrResults() throws {
        let raw = try String(contentsOf: Self.fixtureLog, encoding: .utf8)
        // The fixture really holds both, in arguments and in success and failure results.
        #expect(raw.contains(#"\"SECRET-ARG-5b1d\"}"#) && raw.contains(#"{"_0":"found SECRET-RESULT-8e2c"}"#)
            && raw.contains(#"{"_0":"no note matches SECRET-RESULT-8e2c"}"#))
        let report = try ReceiptLogReader.read(directory: Self.fixtures)
        let table = LogRenderer.table(report, limit: nil, timeZone: .gmt)
        let json = try LogRenderer.json(report, limit: nil)
        for output in [table, json] {
            #expect(output.contains("saveNote"))
            #expect(!output.contains("SECRET"), "\(output)")
        }
    }

    @Test func rendersAnAlignedTableAndJSON() throws {
        let start = Date(timeIntervalSince1970: 1_767_323_045)  // 2026-01-02 03:04:05 UTC
        let report = LogReport(
            directory: "/logs/Notes",
            files: [
                FileStatus(name: "receipts.jsonl", receipts: 5, chain: .verified, ignoredTornLine: false),
                FileStatus(name: "receipts-42.jsonl", receipts: 2,
                           chain: .broken(line: 3, reason: "it does not decode as a receipt"), ignoredTornLine: false),
            ],
            entries: [
                LogEntry(time: start, tool: "lookupNote", kind: .read, result: .ran, latencyMS: 12, file: "receipts.jsonl"),
                LogEntry(time: start + 60, tool: "saveNote", kind: .write, result: .approved, latencyMS: 1250,
                         file: "receipts.jsonl"),
                LogEntry(time: start + 61, tool: "saveNote", kind: .write, result: .denied, latencyMS: 0,
                         file: "receipts-42.jsonl"),
                LogEntry(time: start + 62, tool: "exportAll", kind: .write, result: .interrupted, latencyMS: 0,
                         file: "receipts.jsonl"),
            ])
        let table = LogRenderer.table(report, limit: 3, timeZone: .gmt)
        #expect(table == """
            4 calls, 1 change made, 1 denied. Last call 2026-01-02 03:05:07.

            TIME                 TOOL       KIND   RESULT       LATENCY
            2026-01-02 03:05:05  saveNote   write  approved     1250 ms
            2026-01-02 03:05:06  saveNote   write  denied             -
            2026-01-02 03:05:07  exportAll  write  interrupted        -

            Folder: /logs/Notes
            4 calls: 1 ran, 1 approved, 1 denied, 1 interrupted.
            Showing the last 3.
            interrupted: approved, but the process stopped before it recorded an outcome. Ergon will not run that exact call again.
            receipts.jsonl: 5 receipts, chain verified.
            receipts-42.jsonl: 2 receipts, chain broken at line 3: it does not decode as a receipt. Only the receipts before it are shown.

            """)
        #expect(!table.contains("\u{2014}") && !table.contains("\u{1B}"))
        #expect(LogRenderer.table(report, limit: nil, timeZone: TimeZone(secondsFromGMT: 3 * 3600)!)
            .contains("2026-01-02 06:04:05  lookupNote  read   ran            12 ms"))

        var hostile = report
        hostile.entries = [LogEntry(time: start, tool: "x\u{1B}[2J\u{202E}y", kind: .read, result: .ran, latencyMS: 1,
                                    file: "receipts.jsonl")]
        #expect(LogRenderer.table(hostile, limit: nil, timeZone: .gmt).contains("  x?[2J?y  read"))

        let json = try LogRenderer.json(report, limit: 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LogReport.self, from: Data(json.utf8))
        #expect(decoded.files == report.files && decoded.entries == [report.entries[3]])
        #expect(json.contains(#""time" : "2026-01-02T03:05:07Z""#) && json.contains(#""state" : "broken""#))
    }

    @Test func filtersChooseWhatIsShownAndTheSummarySaysItInOneLine() {
        func entry(_ second: Int, _ tool: String, _ kind: LogEntry.Kind, _ result: LogEntry.Result, _ client: String?) -> LogEntry {
            LogEntry(time: Date(timeIntervalSince1970: Double(second)), tool: tool, kind: kind, result: result, latencyMS: 1, file: "receipts.jsonl", client: client)
        }
        let entries = [
            entry(100, "invoiceTotal", .read, .ran, "Codex"), entry(200, "logWork", .write, .approved, "Codex"),
            entry(300, "logWork", .write, .denied, "claude-ai"), entry(400, "invoiceTotal", .read, .ran, nil),
        ]
        func tools(_ filter: LogFilter) -> [Int] { entries.filter(filter.matches).map { Int($0.time.timeIntervalSince1970) } }
        #expect(tools(LogFilter()) == [100, 200, 300, 400])
        #expect(tools(LogFilter(client: "codex")) == [100, 200])
        #expect(tools(LogFilter(client: "-")) == [400])
        #expect(tools(LogFilter(tools: ["logWork"])) == [200, 300])
        #expect(tools(LogFilter(results: [.denied, .approved])) == [200, 300])
        #expect(tools(LogFilter(kind: .read)) == [100, 400])
        // since is included, until is not, so two windows that meet never show a call twice.
        #expect(tools(LogFilter(since: Date(timeIntervalSince1970: 200), until: Date(timeIntervalSince1970: 400))) == [200, 300])
        #expect(tools(LogFilter(client: "Codex", kind: .write)) == [200])

        #expect(LogFilter.result("not-run") == .notRun && LogFilter.result("Denied") == .denied && LogFilter.result("nope") == nil)
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(LogFilter.moment("2h", now: now) == now.addingTimeInterval(-7200))
        #expect(LogFilter.moment("7d", now: now) == now.addingTimeInterval(-604_800))
        #expect(LogFilter.moment("1970-01-02", timeZone: .gmt) == Date(timeIntervalSince1970: 86_400))
        #expect(LogFilter.moment("1970-01-02 01:30", timeZone: .gmt) == Date(timeIntervalSince1970: 91_800))
        #expect(LogFilter.moment("soon") == nil && LogFilter.moment("0h") == nil && LogFilter.moment("1970-13-40") == nil)

        let report = LogReport(directory: "/r", files: [], entries: entries.filter(LogFilter(client: "codex").matches))
        let table = LogRenderer.table(report, limit: nil, timeZone: .gmt, filteredFrom: 4)
        #expect(table.hasPrefix("2 calls by 1 client, 1 change made. Last call 1970-01-01 00:03:20.\n"))
        #expect(table.contains("Matching 2 of 4 calls in the log."))
        let all = LogRenderer.table(LogReport(directory: "/r", files: [], entries: entries), limit: nil, timeZone: .gmt)
        #expect(all.hasPrefix("4 calls by 2 clients and unnamed callers, 1 change made, 1 denied. Last call 1970-01-01 00:06:40.\n"))
        #expect(!all.contains("Matching"))
        let none = LogRenderer.table(LogReport(directory: "/r", files: [], entries: []), limit: nil, timeZone: .gmt, filteredFrom: 4)
        #expect(none.hasPrefix("No call matches.\n"))
    }

    @Test func resolvesTheFolderForAnApp() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let support = "/Users/someone/Library/Application Support"
        func folder(_ app: String, _ override: String? = nil, _ env: [String: String] = [:]) -> String {
            ReceiptLogReader.directory(app: app, override: override, environment: env, home: home).path
        }
        #expect(folder("My Notes!") == "\(support)/MyNotes/Ergon")
        #expect(folder("Caf\u{E9}_2-b") == "\(support)/Caf\u{E9}_2-b/Ergon")
        #expect(folder("../..") == "\(support)/App/Ergon")
        #expect(folder("Notes", nil, ["ERGON_RECEIPTS_DIR": "/tmp/r"]) == "/tmp/r")
        #expect(folder("Notes", "/x/y", ["ERGON_RECEIPTS_DIR": "/tmp/r"]) == "/x/y")
        #expect(folder("Notes", "", ["ERGON_RECEIPTS_DIR": ""]) == "\(support)/Notes/Ergon")
    }

    @Test func listsAppsThatHaveALog() throws {
        try withTemporaryDirectory { home in
            let support = home.appending(path: "Library/Application Support")
            func make(_ path: String) throws {
                let url = support.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
            try make("Notes/Ergon/receipts.jsonl")
            try make("maccy/Ergon/receipts-12.jsonl")
            try make("Empty/Ergon/receipts.lock")
            try make("Other/settings.plist")
            #expect(ReceiptLogReader.apps(home: home) == ["maccy", "Notes"])
            #expect(ReceiptLogReader.apps(home: home.appending(path: "missing")) == [])
        }
    }

    @Test func saysWhatToDoWhenThereIsNoLog() throws {
        try withTemporaryDirectory { home in
            let missing = home.appending(path: "nowhere")
            #expect(throws: LogError.noLogs(directory: missing.path)) { try ReceiptLogReader.read(directory: missing) }
            #expect(LogError.noLogs(directory: "/d").description
                == "No receipt log in /d. Build the app and call one of its tools through its MCP server, "
                + "or pass --dir with the folder that holds receipts.jsonl. A signed app in the App Sandbox keeps it in "
                + "~/Library/Containers/<bundle id>/Data/Library/Application Support/<app>/Ergon.")
            #expect(throws: LogError.noApps(searched: home.appending(path: "Library/Application Support").path)) {
                try LogCommand.run(app: nil, environment: [:], home: home)
            }

            let notes = home.appending(path: "Library/Application Support/Notes/Ergon")
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            try Data().write(to: notes.appending(path: "receipts.lock"))
            #expect(throws: LogError.noLogs(directory: notes.path)) {
                try LogCommand.run(app: "Notes", environment: [:], home: home)
            }
            try writeLog([Spec("peek", .autoRead, .success("x"))], to: notes.appending(path: "receipts.jsonl"))
            let only = try LogCommand.run(app: nil, environment: [:], home: home, timeZone: .gmt)
            #expect(only.verified && only.text.contains("peek") && only.text.contains("Folder: \(notes.path)"))

            let maccy = home.appending(path: "Library/Application Support/Maccy/Ergon")
            try FileManager.default.createDirectory(at: maccy, withIntermediateDirectories: true)
            try writeLog([Spec("copy", .autoRead, .success("x"))], to: maccy.appending(path: "receipts.jsonl"))
            #expect(throws: LogError.severalApps(["Maccy", "Notes"])) {
                try LogCommand.run(app: nil, environment: [:], home: home)
            }
            let named = try LogCommand.run(app: nil, json: true, environment: ["ERGON_RECEIPTS_DIR": maccy.path], home: home)
            #expect(named.text.contains(#""tool" : "copy""#))
        }
    }
}

// MARK: - Helpers

extension ChainStatus {
    var brokenLine: Int? {
        if case let .broken(line, _) = self { return line }
        return nil
    }
}

struct Spec {
    var tool: String
    var decision: MirrorReceipt.Decision
    var outcome: MirrorReceipt.Outcome
    var key: String?
    var at: TimeInterval?
    var latency: Int

    init(_ tool: String, _ decision: MirrorReceipt.Decision, _ outcome: MirrorReceipt.Outcome,
         key: String? = nil, at: TimeInterval? = nil, latency: Int = 0) {
        self.tool = tool
        self.decision = decision
        self.outcome = outcome
        self.key = key
        self.at = at
        self.latency = latency
    }
}

/// Writes a chained log with the mirror. The mirror's bytes are checked against the store's by
/// `readsAndVerifiesALogTheStoreWrote`, so these logs are what the store would write.
/// Without `at`, receipts are one second apart in order.
func writeLog(_ specs: [Spec], to url: URL) throws {
    let start = Date(timeIntervalSince1970: 1_767_323_045)
    var previous = MirrorReceipt.genesisHash
    var data = Data()
    for (index, spec) in specs.enumerated() {
        let receipt = MirrorReceipt(body: .init(
            id: UUID(), timestamp: start + (spec.at ?? TimeInterval(index)), intent: "", toolName: spec.tool,
            argumentsJSON: "{}", idempotencyKey: spec.key, decision: spec.decision, outcome: spec.outcome,
            latencyMS: spec.latency, prevHash: previous))
        data.append(try MirrorReceipt.canonicalEncoder.encode(receipt))
        data.append(0x0A)
        previous = receipt.hash
    }
    try data.write(to: url)
}

func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = URL.temporaryDirectory.appending(path: "ergon-log-tests-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}
