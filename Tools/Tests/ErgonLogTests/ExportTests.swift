import CryptoKit
import Foundation
import Testing
@testable import ErgonLog

/// `ergon log --export` and `ergon log verify`: what a reader who only has the file can check,
/// and the one thing they cannot without the exporter's fingerprint.
@Suite("Receipt export")
struct ExportTests {
    static let specs = [
        Spec("lookup", .autoRead, .success("a")), Spec("save", .approved, .pending, key: "k1"),
        Spec("save", .approved, .success("saved"), key: "k1"), Spec("save", .denied, .denied, key: "k2"),
    ]

    private struct Made {
        let folder: URL
        let file: URL
        let key: URL
        let exported: LogExport.Exported
    }

    /// Two logs with their heads, exported.
    private func make(_ directory: URL, breakLog: Bool = false) throws -> Made {
        let folder = directory.appending(path: "Ergon")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["receipts.jsonl", "receipts-77.jsonl"] {
            let log = folder.appending(path: name)
            try writeLog(Self.specs, to: log)
            let lines = try Data(contentsOf: log).split(separator: 0x0A)
            let last = try MirrorReceipt.decoder.decode(MirrorReceipt.self, from: Data(lines[3]))
            try Data(#"{"count":4,"lastHash":"\#(last.hash)"}"#.utf8).write(to: log.appendingPathExtension("head"))
            if breakLog, name == "receipts.jsonl" {
                try Data([lines[0], lines[2], lines[3]].map { Data($0) + [0x0A] }.joined()).write(to: log)
            }
        }
        let file = directory.appending(path: "out.json"), key = directory.appending(path: "keys/export-key")
        let exported = try LogExport.export(
            directory: folder, app: "Ledger", to: file, keyURL: key, now: Date(timeIntervalSince1970: 1_800_000_000))
        return Made(folder: folder, file: file, key: key, exported: exported)
    }

    private func document(_ url: URL) throws -> LogExport.Document {
        try JSONDecoder().decode(LogExport.Document.self, from: Data(contentsOf: url))
    }

    private func write(_ document: LogExport.Document, to url: URL) throws {
        try JSONEncoder().encode(document).write(to: url)
    }

    private func listing(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().map { name in
            let data = try Data(contentsOf: folder.appending(path: name))
            return "\(name):\(SHA256.hash(data: data).description)"
        }
    }

    @Test func anExportVerifiesOnItsOwnAndTheLogFolderIsOnlyRead() throws {
        try withTemporaryDirectory { directory in
            let folder = directory.appending(path: "Ergon")
            let made = try make(directory)
            #expect(made.exported.receipts == 8 && made.exported.files == 2 && made.exported.verified)
            #expect(made.exported.text.contains("Exported 8 receipts from 2 logs"))
            #expect(made.exported.text.contains("ergon log verify out.json --key \"\(made.exported.fingerprint)\""))

            // Checked from the file alone: the folder it came from is gone.
            try FileManager.default.removeItem(at: folder)
            let verdict = try LogExport.verify(file: made.file)
            #expect(verdict.ok && verdict.signatureValid && verdict.signerMatches == nil && verdict.problems.isEmpty)
            #expect(verdict.files.map(\.name) == ["receipts.jsonl", "receipts-77.jsonl"] && verdict.files.allSatisfy { $0.receipts == 4 })
            #expect(verdict.app == "Ledger" && verdict.exportedAt == "2027-01-15T08:00:00Z")
            #expect(verdict.fingerprint == made.exported.fingerprint)
            // Without a fingerprint to compare, the answer says what is not known.
            #expect(verdict.text.hasPrefix("OK: 8 receipts in 2 logs") && verdict.text.contains("Nothing here says whose key that is"))
        }
        // The export made nothing in the folder and changed nothing.
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let before = try listing(made.folder)
            _ = try LogExport.export(directory: made.folder, app: "Ledger", to: directory.appending(path: "again.json"), keyURL: made.key)
            #expect(try listing(made.folder) == before)
        }
    }

    @Test func theExpectedFingerprintIsCheckedInAnySpelling() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let print = made.exported.fingerprint
            #expect(print.count == 39 && print.split(separator: " ").count == 8)
            for spelling in [print, print.uppercased(), print.replacingOccurrences(of: " ", with: ""), print.replacingOccurrences(of: " ", with: ":")] {
                let verdict = try LogExport.verify(file: made.file, expectedKey: spelling)
                #expect(verdict.ok && verdict.signerMatches == true && verdict.text.contains("Signed with the key you expected"))
            }
            // Part of a fingerprint, or another one, is not a match.
            for wrong in [String(print.prefix(9)), "", String(print.reversed()), "0000 0000 0000 0000 0000 0000 0000 0000"] {
                let verdict = try LogExport.verify(file: made.file, expectedKey: wrong)
                #expect(!verdict.ok && verdict.signerMatches == false && verdict.text.hasPrefix("FAILED"))
            }
        }
    }

    @Test func aChangedReceiptIsCaughtEvenWhenItsDigestIsFixed() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            var changed = try document(made.file)
            changed.files[0].lines[3] = changed.files[0].lines[3].replacingOccurrences(of: #""decision":"denied""#, with: #""decision":"approved""#)
            #expect(changed.files[0].lines[3].contains("approved"))
            try write(changed, to: made.file)
            var verdict = try LogExport.verify(file: made.file)
            #expect(!verdict.ok && verdict.signatureValid)
            #expect(verdict.problems.contains("receipts.jsonl: its lines do not match its digest"))
            #expect(verdict.problems.contains { $0.contains("chain broken at line 4") })
            // The editor fixes the digest too. Now the signature no longer covers the file.
            changed.files[0].sha256 = LogExport.digest(changed.files[0].lines)
            try write(changed, to: made.file)
            verdict = try LogExport.verify(file: made.file)
            #expect(!verdict.ok && !verdict.signatureValid)
        }
    }

    @Test func removedReceiptsARemovedLogAndChangedLabelsAreCaught() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let original = try document(made.file)
            let edits: [(String, (inout LogExport.Document) -> Void)] = [
                ("the last receipt is cut off", { $0.files[0].lines.removeLast(); $0.files[0].sha256 = LogExport.digest($0.files[0].lines) }),
                ("the last receipt and the head are cut off", {
                    $0.files[0].lines.removeLast(); $0.files[0].sha256 = LogExport.digest($0.files[0].lines); $0.files[0].head = nil
                }),
                ("a whole log is left out", { $0.files.removeLast() }),
                // The head is what shows receipts deleted from the end of a log, so it is signed too.
                ("the head is removed", { $0.files[0].head = nil }),
                ("the head names another receipt", { $0.files[0].head = MirrorHead(count: 4, lastHash: String(repeating: "a", count: 64)) }),
                ("the head counts fewer", { $0.files[0].head = MirrorHead(count: 3, lastHash: $0.files[0].head?.lastHash ?? "") }),
                ("a log is renamed", { $0.files[1].name = "receipts-78.jsonl" }),
                ("the app is renamed", { $0.app = "Other" }),
                ("the date is changed", { $0.exportedAt = "2020-01-01T00:00:00Z" }),
                ("a torn line is hidden", { $0.files[0].tornLine = true }),
                ("the signature is removed", { $0.signature.value = "" }),
                ("the signature is of another kind", { $0.signature.algorithm = "none" }),
            ]
            for (what, edit) in edits {
                var changed = original
                edit(&changed)
                try write(changed, to: made.file)
                let verdict = try LogExport.verify(file: made.file, expectedKey: made.exported.fingerprint)
                #expect(!verdict.ok && !verdict.signatureValid, "\(what)")
            }
        }
    }

    /// The limit, kept as a test: a file signed again with another key verifies on its own. Only
    /// the fingerprint, given to the reader another way, tells the two apart.
    @Test func aFileSignedAgainByAnotherKeyIsCaughtOnlyWithTheFingerprint() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            var forged = try document(made.file)
            forged.files[1].lines.removeAll()
            forged.files[1].sha256 = LogExport.digest([])
            forged.files[1].head = nil
            let other = Curve25519.Signing.PrivateKey()
            forged.signature.publicKey = other.publicKey.rawRepresentation.base64EncodedString()
            forged.signature.value = try other.signature(for: Data(try #require(LogExport.signedText(forged)).utf8)).base64EncodedString()
            try write(forged, to: made.file)
            let alone = try LogExport.verify(file: made.file)
            #expect(alone.ok && alone.fingerprint != made.exported.fingerprint)
            let checked = try LogExport.verify(file: made.file, expectedKey: made.exported.fingerprint)
            #expect(!checked.ok && checked.signatureValid && checked.signerMatches == false)
            #expect(checked.problems == ["it was signed with key \(alone.fingerprint), not with the key you expected"])
        }
    }

    @Test func aLogThatWasAlreadyBrokenIsExportedAndReportedBroken() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory, breakLog: true)
            #expect(!made.exported.verified && made.exported.receipts == 5)
            #expect(made.exported.text.contains("warning: receipts.jsonl: chain broken at line 2"))
            let verdict = try LogExport.verify(file: made.file)
            // The file is what was exported, and what was exported does not verify.
            #expect(!verdict.ok && verdict.signatureValid)
            #expect(verdict.problems.count == 1 && verdict.problems[0].hasPrefix("receipts.jsonl: chain broken at line 2"))
        }
    }

    @Test func aHalfWrittenLastLineIsLeftOutAndSaid() throws {
        try withTemporaryDirectory { directory in
            let folder = directory.appending(path: "Ergon")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let log = folder.appending(path: "receipts.jsonl")
            try writeLog(Self.specs, to: log)
            try (Data(contentsOf: log) + Data(#"{"id":"half"#.utf8)).write(to: log)
            let file = directory.appending(path: "out.json")
            let exported = try LogExport.export(directory: folder, app: "Ledger", to: file, keyURL: directory.appending(path: "key"))
            #expect(exported.receipts == 4 && exported.verified)
            let verdict = try LogExport.verify(file: file)
            #expect(verdict.ok && verdict.files[0].ignoredTornLine && verdict.text.contains("half-written line"))
            let exportedText = try String(contentsOf: file, encoding: .utf8)
            #expect(!exportedText.contains("half"))
        }
    }

    @Test func aReceiptWithALineSeparatorCharacterInsideStaysOneLine() throws {
        try withTemporaryDirectory { directory in
            let folder = directory.appending(path: "Ergon")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeLog([Spec("note", .autoRead, .success("one\u{2028}two\r\u{85}three"))], to: folder.appending(path: "receipts.jsonl"))
            let file = directory.appending(path: "out.json")
            let exported = try LogExport.export(directory: folder, app: "Ledger", to: file, keyURL: directory.appending(path: "key"))
            #expect(exported.receipts == 1 && exported.verified)
            #expect(try LogExport.verify(file: file, expectedKey: exported.fingerprint).ok)
        }
    }

    @Test func theKeyIsMadeOnceKeptPrivateAndNeverReplaced() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let mode = try #require(FileManager.default.attributesOfItem(atPath: made.key.path)[.posixPermissions] as? Int)
            #expect(mode == 0o600)
            let bytes = try Data(contentsOf: made.key)
            // The private key is not in the export.
            let exportedText = try String(contentsOf: made.file, encoding: .utf8)
            #expect(!exportedText.contains(String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)))
            let again = try LogExport.export(directory: made.folder, app: "Ledger", to: directory.appending(path: "two.json"), keyURL: made.key)
            let kept = try Data(contentsOf: made.key)
            #expect(again.fingerprint == made.exported.fingerprint && kept == bytes)
            #expect(try LogExport.fingerprint(keyURL: made.key) == made.exported.fingerprint)

            // A key others can read, or one that is damaged, stops the export. It is not replaced.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: made.key.path)
            let third = directory.appending(path: "three.json")
            #expect(throws: ExportError.self) {
                try LogExport.export(directory: made.folder, app: "Ledger", to: third, keyURL: made.key)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: made.key.path)
            try Data("not a key".utf8).write(to: made.key)
            #expect(throws: ExportError.self) {
                try LogExport.export(directory: made.folder, app: "Ledger", to: third, keyURL: made.key)
            }
            let damaged = try Data(contentsOf: made.key)
            #expect(damaged == Data("not a key".utf8) && !FileManager.default.fileExists(atPath: third.path))
        }
    }

    @Test func anExistingFileIsNotOverwrittenAndAFolderWithoutLogsIsAnError() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let before = try Data(contentsOf: made.file)
            #expect(throws: ExportError.exists(made.file.path)) {
                try LogExport.export(directory: made.folder, app: "Ledger", to: made.file, keyURL: made.key)
            }
            let after = try Data(contentsOf: made.file)
            #expect(after == before)
            let empty = directory.appending(path: "empty")
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            #expect(throws: LogError.noLogs(directory: empty.path)) {
                try LogExport.export(directory: empty, app: "Ledger", to: directory.appending(path: "none.json"), keyURL: made.key)
            }
        }
    }

    @Test func filesThatAreNotExportsAreRefusedWithAReason() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "x.json")
            for (text, reason) in [
                ("hello", "it is not JSON with a format field"), ("{}", "it is not JSON with a format field"),
                (#"{"format":"dev.ergon.receipts-export/9"}"#, "its format is dev.ergon.receipts-export/9, this version reads dev.ergon.receipts-export/1"),
                (#"{"format":"dev.ergon.receipts-export/1","files":3}"#, "a field is missing or has the wrong type"),
            ] {
                try Data(text.utf8).write(to: file)
                #expect(throws: ExportError.notAnExport(file: file.path, reason: reason)) { try LogExport.verify(file: file) }
            }
            #expect(throws: ExportError.self) { try LogExport.verify(file: directory.appending(path: "missing.json")) }
        }
    }

    /// The logs are readable only by the user, so a copy of them is too. The first version wrote
    /// the export with the default mode, which other users of the Mac can read.
    @Test func theExportIsReadableOnlyByTheUser() throws {
        try withTemporaryDirectory { directory in
            let made = try make(directory)
            let mode = try #require(FileManager.default.attributesOfItem(atPath: made.file.path)[.posixPermissions] as? Int)
            #expect(mode == 0o600)
        }
    }

    /// An app writes its own receipts folder. A link it leaves there under a log's name must not
    /// pull another file of the user's into a report or an export.
    @Test func aLinkNamedLikeALogIsNotRead() throws {
        try withTemporaryDirectory { directory in
            let folder = directory.appending(path: "Ergon")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeLog(Self.specs, to: folder.appending(path: "receipts.jsonl"))
            let secret = directory.appending(path: "private-key")
            try Data("SECRET-KEY-MATERIAL\n".utf8).write(to: secret)
            try FileManager.default.createSymbolicLink(at: folder.appending(path: "receipts-z.jsonl"), withDestinationURL: secret)
            #expect(ReceiptLogReader.logFiles(in: folder).map(\.lastPathComponent) == ["receipts.jsonl"])
            let file = directory.appending(path: "out.json")
            _ = try LogExport.export(
                directory: folder, app: "Timesheet", to: file, keyURL: directory.appending(path: "keys/export-key"),
                now: Date(timeIntervalSince1970: 1_800_000_000))
            #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("SECRET-KEY-MATERIAL"))
        }
    }

    @Test func theKeyPathComesFromTheEnvironmentOrTheHomeFolder() {
        let home = URL(filePath: "/Users/someone")
        #expect(LogExport.keyURL(environment: [:], home: home).path == "/Users/someone/Library/Application Support/Ergon/export-key")
        #expect(LogExport.keyURL(environment: ["ERGON_EXPORT_KEY": "/tmp/k"], home: home).path == "/tmp/k")
    }
}
