import CryptoKit
import Foundation

/// Why an export or its check could not be done. Each message is one line.
public enum ExportError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case exists(String)
    case badKey(file: String, reason: String)
    case notAnExport(file: String, reason: String)
    case cannotWrite(file: String, reason: String)

    public var description: String {
        switch self {
        case let .exists(file): "\(file) already exists. Choose another name or remove it first."
        case let .badKey(file, reason): "The signing key in \(file) cannot be used: \(reason). Nothing was exported."
        case let .notAnExport(file, reason): "\(file) is not a receipts export this version can read: \(reason)."
        case let .cannotWrite(file, reason): "Cannot write \(file): \(reason)"
        }
    }

    public var errorDescription: String? { description }
}

/// `ergon log --export <file>` and `ergon log verify <file>`.
///
/// An export is one JSON file that holds every receipt line of an app's logs, byte for byte, with
/// an Ed25519 signature over a digest of each log. `verify` checks the signature, the digests and
/// every hash chain again, with no access to the Mac the export came from.
///
/// What a good check shows: the file is what the holder of the signing key exported, and each log
/// in it is a whole, unedited chain. What it does not show: who holds the key, unless the reader
/// got the key's fingerprint another way and passes it to `verify`; or that the log was honest
/// before it was exported, because a person who can write the receipt folder can rebuild a chain.
public enum LogExport {
    public static let format = "dev.ergon.receipts-export/1"

    struct Document: Codable {
        var format: String
        var app: String
        var exportedAt: String
        var files: [File]
        var signature: Signature
    }

    struct File: Codable {
        var name: String
        /// SHA-256 of the lines, each followed by a line feed.
        var sha256: String
        var head: MirrorHead?
        /// True when the log ended in a half-written line, which is left out.
        var tornLine: Bool
        var lines: [String]
    }

    struct Signature: Codable {
        var algorithm: String
        var publicKey: String
        var value: String
    }

    public struct Exported: Sendable, Equatable {
        public var receipts: Int
        public var files: Int
        public var fingerprint: String
        /// False when a log's chain was already broken when it was exported.
        public var verified: Bool
        public var text: String
    }

    public struct Verdict: Sendable, Equatable {
        /// True when the signature holds, the signer is the expected one if one was given, every
        /// digest matches and every chain verifies.
        public var ok: Bool
        public var signatureValid: Bool
        /// nil when no fingerprint was given to compare with.
        public var signerMatches: Bool?
        public var fingerprint: String
        public var app: String
        public var exportedAt: String
        public var files: [FileStatus]
        public var problems: [String]
        public var text: String
    }

    // MARK: Key

    /// `$ERGON_EXPORT_KEY`, else `<home>/Library/Application Support/Ergon/export-key`.
    public static func keyURL(environment: [String: String], home: URL) -> URL {
        if let path = environment["ERGON_EXPORT_KEY"], !path.isEmpty { return URL(filePath: path) }
        return home.appending(path: "Library/Application Support/Ergon/export-key")
    }

    /// The key in `url`, made on first use. The file holds the private key in base64 and is
    /// readable by its owner only. A file that is there but unusable is an error, never replaced.
    static func signingKey(at url: URL) throws -> Curve25519.Signing.PrivateKey {
        if let data = FileManager.default.contents(atPath: url.path) {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
                throw ExportError.badKey(file: url.path, reason: "it is not an Ed25519 key in base64")
            }
            let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
            guard mode & 0o077 == 0 else {
                throw ExportError.badKey(file: url.path, reason: "other users can read it; run chmod 600 on it, or remove it to make a new key")
            }
            return key
        }
        let key = Curve25519.Signing.PrivateKey()
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw ExportError.badKey(file: url.path, reason: error.localizedDescription)
        }
        // Created with its final mode, and never over a file that appeared meanwhile.
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ExportError.badKey(file: url.path, reason: String(cString: strerror(errno))) }
        defer { close(fd) }
        let bytes = Array((key.rawRepresentation.base64EncodedString() + "\n").utf8)
        guard write(fd, bytes, bytes.count) == bytes.count else {
            unlink(url.path)
            throw ExportError.badKey(file: url.path, reason: "it could not be written")
        }
        return key
    }

    /// The first 32 hex digits of the SHA-256 of a public key, in groups of four.
    static func fingerprint(_ publicKey: Data) -> String {
        let hex = SHA256.hash(data: publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { offset in
            String(hex.dropFirst(offset).prefix(4))
        }.joined(separator: " ")
    }

    /// The fingerprint of the key in `url`, making the key if there is none yet.
    public static func fingerprint(keyURL url: URL) throws -> String {
        fingerprint(try signingKey(at: url).publicKey.rawRepresentation)
    }

    private static func normalized(_ fingerprint: String) -> String {
        fingerprint.lowercased().filter { $0.isHexDigit }
    }

    // MARK: Export

    /// What the signature covers: every field of the file except the lines themselves, which the
    /// digests stand for. One value per line, so no value may hold a line break.
    static func signedText(_ document: Document) -> String? {
        var parts = [document.format, document.app, document.exportedAt, String(document.files.count)]
        for file in document.files {
            parts += [
                file.name, file.sha256, String(file.lines.count), file.head.map { String($0.count) } ?? "-",
                file.head?.lastHash ?? "-", file.tornLine ? "torn" : "whole",
            ]
        }
        guard parts.allSatisfy({ !$0.utf8.contains(0x0A) }) else { return nil }
        return parts.joined(separator: "\n") + "\n"
    }

    static func digest(_ lines: [String]) -> String {
        var hasher = SHA256()
        for line in lines {
            hasher.update(data: Data(line.utf8))
            hasher.update(data: Data([0x0A]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Writes every log in `directory` to `destination` and signs it with the key in `keyURL`.
    /// The receipt folder is only read.
    public static func export(
        directory: URL, app: String, to destination: URL, keyURL: URL, now: Date = Date()
    ) throws -> Exported {
        let logs = ReceiptLogReader.logFiles(in: directory)
        guard !logs.isEmpty else { throw LogError.noLogs(directory: directory.path) }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw ExportError.exists(destination.path) }
        var files: [File] = []
        var statuses: [FileStatus] = []
        for url in logs {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw LogError.unreadable(file: url.path, reason: error.localizedDescription)
            }
            // Split on the line feed byte, as the store does. A receipt may hold other characters
            // that count as line breaks in text, such as U+2028, and those stay inside their line.
            var pieces = data.split(separator: 0x0A, omittingEmptySubsequences: false)
            // What follows the last line feed is empty for a whole log, or a half-written line.
            let torn = !(pieces.popLast() ?? Data()).isEmpty
            var lines: [String] = []
            for piece in pieces {
                guard let line = String(data: Data(piece), encoding: .utf8) else {
                    throw LogError.unreadable(file: url.path, reason: "line \(lines.count + 1) is not UTF-8 text")
                }
                lines.append(line)
            }
            let head = (try? Data(contentsOf: url.appendingPathExtension("head")))
                .flatMap { try? JSONDecoder().decode(MirrorHead.self, from: $0) }
            let file = File(name: url.lastPathComponent, sha256: digest(lines), head: head, tornLine: torn, lines: lines)
            files.append(file)
            statuses.append(status(of: file))
        }
        let key = try signingKey(at: keyURL)
        var document = Document(
            format: format, app: app.replacingOccurrences(of: "\n", with: " "), exportedAt: ISO8601DateFormatter().string(from: now), files: files,
            signature: Signature(algorithm: "ed25519", publicKey: key.publicKey.rawRepresentation.base64EncodedString(), value: ""))
        guard let text = signedText(document), let signature = try? key.signature(for: Data(text.utf8)) else {
            throw ExportError.cannotWrite(file: destination.path, reason: "a log file name holds a line break")
        }
        document.signature.value = signature.base64EncodedString()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Made with its final mode and never over another file: the logs are private, so is a copy.
        let bytes: Data
        do {
            bytes = try encoder.encode(document)
        } catch {
            throw ExportError.cannotWrite(file: destination.path, reason: error.localizedDescription)
        }
        let fd = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if errno == EEXIST { throw ExportError.exists(destination.path) }
            throw ExportError.cannotWrite(file: destination.path, reason: String(cString: strerror(errno)))
        }
        let written = bytes.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
        close(fd)
        guard written else {
            unlink(destination.path)
            throw ExportError.cannotWrite(file: destination.path, reason: "the disk did not take the whole file")
        }
        let print = fingerprint(key.publicKey.rawRepresentation)
        let receipts = statuses.reduce(0) { $0 + $1.receipts }
        let verified = statuses.allSatisfy { $0.chain == .verified }
        var out = ["Exported \(receipts) \(receipts == 1 ? "receipt" : "receipts") from \(files.count) \(files.count == 1 ? "log" : "logs") to \(destination.path)"]
        for status in statuses where status.chain != .verified {
            out.append("warning: \(status.name): \(status.chain.summary)")
        }
        out += [
            "Signed with key \(print)",
            "The file holds the receipts as the app stored them. If the app records arguments and results, they are in it.",
            "Only you can read it. Send it the way you would send the receipts themselves.",
            "Give the reader the fingerprint another way than with the file, so they can run:",
            "  ergon log verify \(destination.lastPathComponent) --key \"\(print)\"",
        ]
        return Exported(receipts: receipts, files: files.count, fingerprint: print, verified: verified, text: out.joined(separator: "\n"))
    }

    private static func status(of file: File) -> FileStatus {
        let data = Data(file.lines.map { $0 + "\n" }.joined().utf8)
        let parsed = ReceiptLogReader.parse(data, head: file.head)
        return FileStatus(name: file.name, receipts: parsed.receipts.count, chain: parsed.chain, ignoredTornLine: file.tornLine)
    }

    // MARK: Verify

    /// Checks an export. `expectedKey` is the fingerprint the reader got from the exporter.
    public static func verify(file url: URL, expectedKey: String? = nil) throws -> Verdict {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw ExportError.notAnExport(file: url.path, reason: "it cannot be read")
        }
        guard let probe = try? JSONDecoder().decode([String: AnyValue].self, from: data), case .string(let found)? = probe["format"] else {
            throw ExportError.notAnExport(file: url.path, reason: "it is not JSON with a format field")
        }
        guard found == format else {
            throw ExportError.notAnExport(file: url.path, reason: "its format is \(found.prefix(60)), this version reads \(format)")
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw ExportError.notAnExport(file: url.path, reason: "a field is missing or has the wrong type")
        }
        var problems: [String] = []
        var signatureValid = false
        var print = "unknown"
        if document.signature.algorithm == "ed25519", let raw = Data(base64Encoded: document.signature.publicKey),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
            let signature = Data(base64Encoded: document.signature.value), let text = signedText(document)
        {
            print = fingerprint(raw)
            signatureValid = key.isValidSignature(signature, for: Data(text.utf8))
        }
        if !signatureValid { problems.append("the signature does not match the file: it was changed after it was signed, or it was never signed") }
        var signerMatches: Bool?
        if let expectedKey {
            let matches = normalized(expectedKey).count == 32 && normalized(expectedKey) == normalized(print)
            signerMatches = matches
            if !matches { problems.append("it was signed with key \(print), not with the key you expected") }
        }
        var statuses: [FileStatus] = []
        if Set(document.files.map(\.name)).count != document.files.count { problems.append("a log name appears twice") }
        for file in document.files {
            if file.lines.contains(where: { $0.utf8.contains(0x0A) }) || digest(file.lines) != file.sha256 {
                problems.append("\(file.name): its lines do not match its digest")
            }
            let status = status(of: file)
            statuses.append(status)
            if status.chain != .verified { problems.append("\(file.name): \(status.chain.summary)") }
        }
        let receipts = statuses.reduce(0) { $0 + $1.receipts }
        var out: [String] = []
        if problems.isEmpty {
            out.append("OK: \(receipts) \(receipts == 1 ? "receipt" : "receipts") in \(statuses.count) \(statuses.count == 1 ? "log" : "logs"), "
                + "exported \(document.exportedAt) for \(document.app.isEmpty ? "an app" : document.app). Every chain verifies and the signature holds.")
            if signerMatches == true {
                out.append("Signed with the key you expected, \(print).")
            } else {
                out.append("Signed with key \(print). Nothing here says whose key that is: ask the exporter for their fingerprint "
                    + "and run this again with --key.")
            }
        } else {
            out.append("FAILED: do not rely on this file.")
            out += problems.map { "- \($0)" }
        }
        for status in statuses where status.ignoredTornLine {
            out.append("note: \(status.name) ended in a half-written line when it was exported. That line is not in the file.")
        }
        return Verdict(
            ok: problems.isEmpty, signatureValid: signatureValid, signerMatches: signerMatches, fingerprint: print,
            app: document.app, exportedAt: document.exportedAt, files: statuses, problems: problems, text: out.joined(separator: "\n"))
    }

    /// Enough JSON to read one field before the whole shape is trusted.
    private enum AnyValue: Decodable {
        case string(String)
        case other

        init(from decoder: any Decoder) throws {
            self = (try? decoder.singleValueContainer().decode(String.self)).map(Self.string) ?? .other
        }
    }
}
