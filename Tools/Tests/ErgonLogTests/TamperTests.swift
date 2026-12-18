import Foundation
import Testing
@testable import ErgonLog

/// What `ergon log` notices when someone changes a receipt log, and what it cannot notice.
/// The chain is plain SHA-256 and the head sits next to the log, so it catches damage and
/// careless edits. It does not catch a person who can write the folder and redoes the hashes.
@Suite("Receipt log tampering")
struct TamperTests {
    static let specs = [
        Spec("lookup", .autoRead, .success("a")), Spec("save", .approved, .pending, key: "k1"),
        Spec("save", .approved, .success("saved"), key: "k1"), Spec("lookup", .autoRead, .success("b")),
        Spec("save", .denied, .denied, key: "k2"),
    ]

    /// A five line log with its head, as the store leaves it.
    private func fixture(_ directory: URL, name: String = "receipts.jsonl") throws -> (log: URL, head: URL, lines: [Data]) {
        let log = directory.appending(path: name)
        try writeLog(Self.specs, to: log)
        let lines = try Data(contentsOf: log).split(separator: 0x0A).map { Data($0) }
        let last = try MirrorReceipt.decoder.decode(MirrorReceipt.self, from: lines[4])
        let head = log.appendingPathExtension("head")
        try Data(#"{"count":5,"lastHash":"\#(last.hash)"}"#.utf8).write(to: head)
        return (log, head, lines)
    }

    private func write(_ lines: [Data], to url: URL) throws {
        try Data(lines.map { $0 + [0x0A] }.joined()).write(to: url)
    }

    private func status(_ directory: URL) throws -> (chain: ChainStatus, kept: Int, verified: Bool) {
        let report = try ReceiptLogReader.read(directory: directory)
        let file = try #require(report.files.first { $0.name == "receipts.jsonl" })
        return (file.chain, file.receipts, report.verified)
    }

    @Test func anUntouchedLogVerifies() throws {
        try withTemporaryDirectory { directory in
            _ = try fixture(directory)
            let result = try status(directory)
            #expect(result.chain == .verified && result.kept == 5 && result.verified)
        }
    }

    @Test func linesInAnotherOrderAreCaughtAtTheFirstMovedLine() throws {
        try withTemporaryDirectory { directory in
            let (log, _, lines) = try fixture(directory)
            try write([lines[0], lines[2], lines[1], lines[3], lines[4]], to: log)
            var result = try status(directory)
            #expect(result.chain == .broken(line: 2, reason: "it does not link to line 1") && result.kept == 1 && !result.verified)
            // The pending marker and its result swapped is the edit that would hide an interrupted write.
            try write([lines[1], lines[0], lines[2], lines[3], lines[4]], to: log)
            result = try status(directory)
            #expect(result.chain == .broken(line: 1, reason: "it does not start the chain") && result.kept == 0)
        }
    }

    @Test func aRepeatedLineIsCaught() throws {
        try withTemporaryDirectory { directory in
            let (log, _, lines) = try fixture(directory)
            try write([lines[0], lines[1], lines[2], lines[2], lines[3], lines[4]], to: log)
            let result = try status(directory)
            #expect(result.chain == .broken(line: 4, reason: "it does not link to line 3") && result.kept == 3)
        }
    }

    @Test func aLineFromAnotherLogIsCaught() throws {
        try withTemporaryDirectory { directory in
            let (log, _, lines) = try fixture(directory)
            let other = directory.appending(path: "elsewhere.jsonl")
            try writeLog([Spec("wipe", .approved, .success("done"), key: "x")], to: other)
            let foreign = try Data(contentsOf: other).split(separator: 0x0A).map { Data($0) }[0]
            // In the middle and at the end: a genuine receipt of another chain links to nothing here.
            try write([lines[0], lines[1], foreign, lines[2], lines[3], lines[4]], to: log)
            #expect(try status(directory).chain == .broken(line: 3, reason: "it does not link to line 2"))
            try write(lines + [foreign], to: log)
            let appended = try status(directory)
            #expect(appended.chain == .broken(line: 6, reason: "it does not link to line 5") && appended.kept == 5)
        }
    }

    @Test func removedEndingsAreCaughtWhileTheHeadIsThere() throws {
        try withTemporaryDirectory { directory in
            let (log, _, lines) = try fixture(directory)
            for kept in 0..<5 {
                try write(Array(lines.prefix(kept)), to: log)
                let result = try status(directory)
                #expect(result.chain == .headMismatch(anchored: 5, found: kept) && !result.verified, "\(kept) lines kept")
            }
            // Cut in the middle of the last line: the half line reads as a crash, the count gives it away.
            var data = Data(lines.prefix(4).map { $0 + [0x0A] }.joined())
            data.append(lines[4].prefix(30))
            try data.write(to: log)
            let torn = try status(directory)
            #expect(torn.chain == .headMismatch(anchored: 5, found: 4) && !torn.verified)
        }
    }

    @Test func aLogThatIsNotALogIsReportedNotThrown() throws {
        try withTemporaryDirectory { directory in
            let (log, head, lines) = try fixture(directory)
            let cases: [(String, Data)] = [
                ("binary", Data([0xFF, 0xFE, 0x00, 0x0A, 0x80, 0x0A])), ("empty object", Data("{}\n".utf8)),
                ("a JSON array", Data("[1,2,3]\n".utf8)), ("a blank first line", Data([0x0A]) + lines[0] + [0x0A]),
            ]
            for (name, data) in cases {
                try data.write(to: log)
                let result = try status(directory)
                #expect(result.chain == .broken(line: 1, reason: "it does not decode as a receipt") && result.kept == 0, "\(name)")
            }
            // Emptied, with the head left behind.
            try Data().write(to: log)
            #expect(try status(directory).chain == .headMismatch(anchored: 5, found: 0))
            // A head that is not a head is ignored, as when it was never written.
            try write(lines, to: log)
            try Data("not json".utf8).write(to: head)
            #expect(try status(directory).chain == .verified)
        }
    }

    @Test func damageInAnArchivedLogFailsTheWholeReportAndNamesTheFile() throws {
        try withTemporaryDirectory { directory in
            _ = try fixture(directory)
            let archive = try fixture(directory, name: "receipts-archive-1767323045.jsonl")
            try write([archive.lines[0], archive.lines[1], archive.lines[3], archive.lines[4]], to: archive.log)
            let report = try ReceiptLogReader.read(directory: directory)
            #expect(report.files.map(\.name) == ["receipts.jsonl", "receipts-archive-1767323045.jsonl"])
            #expect(report.files[0].chain == .verified)
            #expect(report.files[1].chain == .broken(line: 3, reason: "it does not link to line 2"))
            #expect(!report.verified)
            #expect(LogRenderer.table(report, limit: nil, timeZone: .gmt).contains("receipts-archive-1767323045.jsonl"))
        }
    }

    // MARK: What it cannot notice

    /// Recorded so the limit is a tested fact and not a surprise. Anyone who can write the
    /// folder is the user, or a program running as the user.
    @Test func aPersonWhoRedoesTheHashesIsNotCaught() throws {
        try withTemporaryDirectory { directory in
            let (log, head, lines) = try fixture(directory)
            // 1. A forged receipt added at the end with a correct hash. A head behind the log is
            //    normal, because the head is written after the line.
            let last = try MirrorReceipt.decoder.decode(MirrorReceipt.self, from: lines[4])
            let forged = MirrorReceipt(body: .init(
                id: UUID(), timestamp: last.timestamp + 1, intent: "", toolName: "wipe", argumentsJSON: "{}",
                idempotencyKey: nil, decision: .approved, outcome: .success("done"), latencyMS: 1, prevHash: last.hash))
            try write(lines + [try MirrorReceipt.canonicalEncoder.encode(forged)], to: log)
            var result = try status(directory)
            #expect(result.chain == .verified && result.kept == 6)

            // 2. The ending removed together with the head.
            try write(Array(lines.prefix(2)), to: log)
            try FileManager.default.removeItem(at: head)
            result = try status(directory)
            #expect(result.chain == .verified && result.kept == 2)

            // 3. The whole log written again from the first line, without the write.
            try writeLog([Spec("lookup", .autoRead, .success("a"))], to: log)
            result = try status(directory)
            #expect(result.chain == .verified && result.kept == 1)
        }
    }
}
