import CryptoKit
import Foundation
import os

/// Append-only JSONL receipt log with a SHA-256 hash chain.
/// One JSON object per line. The chain resumes across launches: on init the
/// store replays the file to recover the last hash and the idempotency
/// indexes, and refuses to open a log that fails verification (fail closed).
/// A torn final line without its newline (crash mid-append) is truncated,
/// not treated as tamper: its append never returned, so nothing executed on
/// its behalf.
package actor ReceiptStore {
    package static let genesisHash = String(repeating: "0", count: 64)

    /// One writer per file per process. A second store on the same path
    /// would hold its own in-memory lastHash and fork the chain.
    /// An unfair lock, not `Mutex`, because `Mutex` needs macOS 15.
    private static let openPaths = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    private let url: URL
    private let ownedPath: String
    private let handle: FileHandle
    private var lastHash: String
    private var receipts: [Receipt]
    private var successByKey: [String: Receipt] = [:]
    private var unresolvedPendingKeys: Set<String> = []
    private var secret: SymmetricKey?

    package static func keyURL(for url: URL) -> URL {
        url.appendingPathExtension("key")
    }

    /// The random key that seals digests and idempotency keys for this log, created on first use.
    ///
    /// It lives in `<log>.key`: 32 bytes, mode 0600. The file must be a regular file owned by this
    /// user; a symlink, another owner or another length is refused, because sealing under a key
    /// someone else chose or can read protects nothing. A new key is written to a temporary file
    /// and hard-linked into place, so two processes starting together agree on one key.
    package func digestKey() throws -> SymmetricKey {
        if let secret { return secret }
        let path = Self.keyURL(for: url).path
        func refuse(_ why: String) -> ErgonError { .receiptKeyUnusable("\(path): \(why)") }
        func existing() throws -> SymmetricKey? {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                throw refuse(errno == ELOOP ? "it is a symbolic link" : String(cString: strerror(errno)))
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw refuse("it is not a regular file") }
            guard info.st_uid == getuid() else { throw refuse("it belongs to another user") }
            guard info.st_size == 32 else { throw refuse("it is not 32 bytes") }
            if info.st_mode & 0o077 != 0, fchmod(fd, 0o600) != 0 { throw refuse("its mode cannot be set to 0600") }
            var bytes = [UInt8](repeating: 0, count: 32)
            guard read(fd, &bytes, 32) == 32 else { throw refuse("it cannot be read") }
            return SymmetricKey(data: bytes)
        }
        if let key = try existing() {
            secret = key
            return key
        }
        let temporary = path + ".\(getpid()).\(UUID().uuidString.prefix(8)).tmp"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw refuse(String(cString: strerror(errno))) }
        defer { unlink(temporary) }
        let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }
        let written = fresh.withUnsafeBytes { write(fd, $0.baseAddress, 32) }
        let synced = fsync(fd)
        close(fd)
        guard written == 32, synced == 0 else { throw refuse("a new key cannot be written") }
        // link fails if another process got there first. Either way, use the key now in place.
        if link(temporary, path) != 0, errno != EEXIST { throw refuse(String(cString: strerror(errno))) }
        guard let key = try existing() else { throw refuse("a new key cannot be read back") }
        secret = key
        return key
    }

    struct Head: Codable, Equatable {
        let count: Int
        let lastHash: String
    }

    package static func headURL(for url: URL) -> URL {
        url.appendingPathExtension("head")
    }

    private static func readHead(for url: URL) -> Head? {
        guard let data = try? Data(contentsOf: headURL(for: url)) else { return nil }
        return try? JSONDecoder().decode(Head.self, from: data)
    }

    private static func writeHead(_ head: Head, for url: URL) {
        guard let data = try? JSONEncoder().encode(head) else { return }
        try? data.write(to: headURL(for: url), options: .atomic)
        // The head holds only a count and a hash, but keep it as private as the log.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: headURL(for: url).path)
    }

    /// The sidecar head anchors the chain's tail: deleting trailing COMPLETE
    /// lines leaves a valid-looking prefix that only the anchor can expose.
    /// A stale head (behind the log) is normal: the head is written after
    /// the append it describes. A head ahead of the log means truncation.
    /// ponytail: the anchor lives next to the log, so a writer who rewrites
    /// both still forges; move the head into the Keychain (or HMAC the
    /// chain) when this must resist a deliberate local attacker.
    private static func headConsistent(_ receipts: [Receipt], url: URL) -> Bool {
        guard let head = readHead(for: url) else { return true }
        guard receipts.count >= head.count else { return false }
        guard head.count > 0 else { return true }
        return receipts[head.count - 1].hash == head.lastHash
    }

    package init(url: URL) throws {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let claimed = Self.openPaths.withLock { $0.insert(path).inserted }
        guard claimed else {
            throw ErgonError.receiptLogInUse(path)
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                #if canImport(UIKit)
                fm.createFile(atPath: url.path, contents: nil,
                              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                           .posixPermissions: 0o600])
                #else
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                #endif
            }
            // With `.full` the log holds arguments and results in plain text. Only this user reads it,
            // even in a folder others can list, and even for a log an older version created.
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let (loaded, validLength) = try Self.loadAndVerify(url: url)
            guard Self.headConsistent(loaded, url: url) else {
                throw ErgonError.corruptReceiptLog("log disagrees with its anchored head: trailing receipts were deleted or rewritten")
            }
            var success: [String: Receipt] = [:]
            var pending: Set<String> = []
            for receipt in loaded {
                Self.applyIndex(receipt, success: &success, pending: &pending)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(validLength))
            try handle.seekToEnd()

            self.url = url
            self.ownedPath = path
            self.receipts = loaded
            self.lastHash = loaded.last?.hash ?? Self.genesisHash
            self.successByKey = success
            self.unresolvedPendingKeys = pending
            self.handle = handle
            Self.writeHead(Head(count: loaded.count,
                                lastHash: loaded.last?.hash ?? Self.genesisHash), for: url)
        } catch {
            Self.openPaths.withLock { _ = $0.remove(path) }
            throw error
        }
    }

    deinit {
        try? handle.close()
        let path = ownedPath
        Self.openPaths.withLock { _ = $0.remove(path) }
    }

    private static func applyIndex(_ receipt: Receipt,
                                   success: inout [String: Receipt],
                                   pending: inout Set<String>) {
        guard let key = receipt.idempotencyKey else { return }
        // Only receipts from a path that reserved first can resolve a pending
        // marker: the approve path, and the auto-run path a reversible tool
        // takes. A denial never follows a reservation, so letting .denied
        // clear a pending would let deny-then-approve resurrect a key whose
        // interrupted execution we are refusing to repeat. An undo does not
        // clear the success either: putting the world back is not permission
        // to do the same thing again under the same key.
        guard receipt.decision == .approved || receipt.decision == .autoRun else { return }
        switch receipt.outcome {
        case .pending:
            pending.insert(key)
        case .success:
            success[key] = receipt
            pending.remove(key)
        case .failure:
            pending.remove(key)
        case .denied:
            break
        }
    }

    private func index(_ receipt: Receipt) {
        Self.applyIndex(receipt, success: &successByKey, pending: &unresolvedPendingKeys)
    }

    @discardableResult
    package func append(intent: String, toolName: String, argumentsJSON: String,
                idempotencyKey: String?, decision: Receipt.Decision,
                outcome: Receipt.Outcome, latencyMS: Int) throws -> Receipt {
        let receipt = Receipt(body: .init(
            id: UUID(), timestamp: Date(), intent: intent, toolName: toolName,
            argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
            decision: decision, outcome: outcome, latencyMS: latencyMS,
            client: ReceiptClient.name, prevHash: lastHash))
        var line = try Receipt.canonicalEncoder.encode(receipt)
        line.append(0x0A)
        try handle.write(contentsOf: line)
        try handle.synchronize()
        lastHash = receipt.hash
        receipts.append(receipt)
        index(receipt)
        // Best effort: a head left behind the log is safe (the log is a
        // superset); a head that cannot be read is skipped at open.
        Self.writeHead(Head(count: receipts.count, lastHash: lastHash), for: url)
        return receipt
    }

    package enum Reservation {
        case reserved
        case alreadySucceeded(Receipt)
    }

    /// Atomic check-and-reserve for one idempotency key. This must be a
    /// single actor call with no internal suspension: two approvals sharing
    /// a key (the model staged the same call twice) race here, and exactly
    /// one may pass. The loser sees the winner's pending marker and fails
    /// closed, or gets the winner's receipt once it succeeded.
    /// `decision` marks which path reserved: an approval, or a reversible
    /// tool running on its own. The marker has to carry it, otherwise the log
    /// claims the user approved something they were never asked about.
    package func reserve(intent: String, toolName: String, argumentsJSON: String,
                 idempotencyKey: String,
                 decision: Receipt.Decision = .approved,
                 successSince: Date = .distantPast) throws -> Reservation {
        // A success older than `successSince` is outside the caller's duplicate window.
        if let prior = successByKey[idempotencyKey], prior.timestamp >= successSince {
            return .alreadySucceeded(prior)
        }
        if unresolvedPendingKeys.contains(idempotencyKey) {
            throw ErgonError.unresolvedExecution(idempotencyKey: idempotencyKey)
        }
        try append(intent: intent, toolName: toolName, argumentsJSON: argumentsJSON,
                   idempotencyKey: idempotencyKey, decision: decision,
                   outcome: .pending, latencyMS: 0)
        return .reserved
    }

    package func successReceipt(for idempotencyKey: String) -> Receipt? {
        successByKey[idempotencyKey]
    }

    package func hasUnresolvedPending(for idempotencyKey: String) -> Bool {
        unresolvedPendingKeys.contains(idempotencyKey)
    }

    package func all() -> [Receipt] {
        receipts
    }

    /// Decodes every complete line and re-verifies the whole chain: each
    /// receipt's hash must match its re-computed body hash, and each
    /// prevHash must equal the previous receipt's hash. Throws on any
    /// mismatch. A trailing segment with no terminating newline is a torn
    /// append from a crash: it is reported via the returned valid length so
    /// the caller can truncate it, because an append that never completed
    /// provably executed nothing (the pending marker protocol writes and
    /// syncs the marker before any execution).
    package static func loadAndVerify(url: URL) throws -> (receipts: [Receipt], validLength: Int) {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return ([], 0) }
        var result: [Receipt] = []
        var expectedPrev = genesisHash
        var offset = data.startIndex
        var line = 1
        while offset < data.endIndex {
            guard let newline = data[offset...].firstIndex(of: 0x0A) else {
                return (result, offset - data.startIndex)
            }
            let lineData = data[offset..<newline]
            guard let receipt = try? Receipt.decoder.decode(Receipt.self, from: lineData),
                  receipt.prevHash == expectedPrev,
                  receipt.hash == Receipt.computeHash(of: receipt.body) else {
                throw ErgonError.corruptReceiptLog("hash chain broken at line \(line)")
            }
            expectedPrev = receipt.hash
            result.append(receipt)
            offset = data.index(after: newline)
            line += 1
        }
        return (result, data.count)
    }

    package static func verifyChain(at url: URL) -> Bool {
        guard let (receipts, _) = try? loadAndVerify(url: url) else { return false }
        return headConsistent(receipts, url: url)
    }
}
