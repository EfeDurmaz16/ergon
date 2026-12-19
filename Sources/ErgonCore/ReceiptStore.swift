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
    /// True when this log is one of several an app keeps in one folder. See ``init(url:shared:)``.
    private let shared: Bool
    /// What the app's other log files say about each duplicate key, by file name.
    private var siblings: [String: Sibling] = [:]

    private struct Sibling {
        let size: UInt64
        let modified: Date?
        var success: [String: Receipt] = [:]
        var pending: Set<String> = []
    }

    package static func keyURL(for url: URL) -> URL {
        url.appendingPathExtension("key")
    }

    /// The names an app's own receipt logs have: `receipts.jsonl`, and `receipts-<x>.jsonl` for
    /// a process that started while another held the first.
    package static func isAppLog(_ name: String) -> Bool {
        name == "receipts.jsonl" || (name.hasPrefix("receipts-") && name.hasSuffix(".jsonl"))
    }

    /// The key file this store seals with. Shared logs use one key for the folder, so the
    /// same call has the same duplicate key in every file.
    private var keyFile: URL {
        shared ? Self.keyURL(for: url.deletingLastPathComponent().appending(path: "receipts.jsonl")) : Self.keyURL(for: url)
    }

    /// The random key that seals digests and idempotency keys for this log, created on first use.
    ///
    /// It lives in `<log>.key`: 32 bytes, mode 0600. The file must be a regular file owned by this
    /// user; a symlink, another owner or another length is refused, because sealing under a key
    /// someone else chose or can read protects nothing. A new key is written to a temporary file
    /// and hard-linked into place, so two processes starting together agree on one key.
    package func digestKey() throws -> SymmetricKey {
        if let secret { return secret }
        let path = keyFile.path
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

    /// - Parameter shared: the folder holds every receipt log of one app (``isAppLog(_:)``), and
    ///   a write recorded in any of them counts for the duplicate rules here. Each file still has
    ///   one writer and its own chain. Without this, two processes of one app, or two launches
    ///   that got different files, would each run the same exactly-once write.
    /// - Parameter rotateAbove: a shared `receipts.jsonl` larger than this many bytes when it is
    ///   opened is set aside as `receipts-archive-<time>.jsonl` and a new one is started, so
    ///   opening stays fast however long the app has been used. Nothing is deleted: the archive
    ///   keeps its chain, `ergon log` still reads it, and its writes still count as duplicates.
    package init(url: URL, shared: Bool = false, rotateAbove: Int = ReceiptStore.defaultRotation) throws {
        self.shared = shared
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
            // One writer per file, across processes too: the lock is taken before the log is read,
            // so nothing read here can be written over, and it goes when the handle closes.
            var handle = try Self.lockedHandle(url, path: path)
            var (loaded, validLength) = try Self.loadAndVerify(url: url)
            guard Self.headConsistent(loaded, url: url) else {
                throw ErgonError.corruptReceiptLog("log disagrees with its anchored head: trailing receipts were deleted or rewritten")
            }
            if shared, url.lastPathComponent == "receipts.jsonl", validLength > rotateAbove,
                try Self.setAside(url, validLength: validLength)
            {
                (loaded, validLength) = ([], 0)
                // The handle follows the file that was set aside. Take the new one.
                try? handle.close()
                if !fm.fileExists(atPath: url.path) {
                    fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                handle = try Self.lockedHandle(url, path: path)
            }
            var success: [String: Receipt] = [:]
            var pending: Set<String> = []
            for receipt in loaded {
                Self.applyIndex(receipt, success: &success, pending: &pending)
            }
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

    /// 4 MiB, about 8000 receipts.
    package static let defaultRotation = 4 << 20

    /// Rename a verified log and its head to an archive name and leave an empty log in its
    /// place. Done under the folder's reservation lock, so another process of the app that is
    /// checking for a duplicate sees the old file or the archive, never neither. False when the
    /// rename did not happen; the log is then used as it is.
    private static func setAside(_ url: URL, validLength: Int) throws -> Bool {
        let directory = url.deletingLastPathComponent()
        let lock = open(directory.appending(path: "receipts.reserve.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX) == 0 else {
            if lock >= 0 { close(lock) }
            return false
        }
        defer { close(lock) }
        // A torn last line never completed. Cut it, so the archive verifies as it stands.
        guard truncate(url.path, off_t(validLength)) == 0 else { return false }
        let stamp = Int(Date().timeIntervalSince1970)
        var archive = directory.appending(path: "receipts-archive-\(stamp).jsonl")
        var attempt = 2
        while FileManager.default.fileExists(atPath: archive.path) {
            archive = directory.appending(path: "receipts-archive-\(stamp)-\(attempt).jsonl")
            attempt += 1
        }
        // The head goes first. If the log's own rename then fails, the log is left without a
        // head, which is allowed; the other order could leave an old head on a new log.
        let head = headURL(for: url)
        if FileManager.default.fileExists(atPath: head.path), rename(head.path, headURL(for: archive).path) != 0 { return false }
        guard rename(url.path, archive.path) == 0 else {
            _ = rename(headURL(for: archive).path, head.path)
            return false
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ErgonError.corruptReceiptLog("a new receipts.jsonl cannot be created after archiving the old one")
        }
        return true
    }

    private static func lockedHandle(_ url: URL, path: String) throws -> FileHandle {
        let handle = try FileHandle(forWritingTo: url)
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            try? handle.close()
            throw ErgonError.receiptLogInUse(path)
        }
        return handle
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
                outcome: Receipt.Outcome, latencyMS: Int,
                undo: Receipt.Undo? = nil, undoName: String? = nil, undoOf: UUID? = nil) throws -> Receipt {
        let sealed = ReceiptCorrelation.id.map { Receipt.Correlation.make(id: $0) }
        let receipt = Receipt(body: .init(
            id: sealed?.receiptID ?? UUID(), timestamp: Date(), intent: intent, toolName: toolName,
            argumentsJSON: argumentsJSON, idempotencyKey: idempotencyKey,
            decision: decision, outcome: outcome, latencyMS: latencyMS,
            client: ReceiptClient.name, undo: undo, undoName: undo == .registered ? Receipt.undoName(undoName) : nil,
            undoOf: undoOf, prevHash: lastHash), correlation: sealed?.0)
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
        // Another process of the same app may be reserving the same key in its own file. One at
        // a time across processes: read what the others wrote, then write the marker.
        let lock = try lockFamily()
        defer { if lock >= 0 { close(lock) } }
        try refreshSiblings()
        // A success older than `successSince` is outside the caller's duplicate window.
        if let prior = latestSuccess(for: idempotencyKey), prior.timestamp >= successSince {
            return .alreadySucceeded(prior)
        }
        if isPending(idempotencyKey) {
            throw ErgonError.unresolvedExecution(idempotencyKey: idempotencyKey)
        }
        try append(intent: intent, toolName: toolName, argumentsJSON: argumentsJSON,
                   idempotencyKey: idempotencyKey, decision: decision,
                   outcome: .pending, latencyMS: 0)
        return .reserved
    }

    /// The latest success under this key, in this log or, for a shared log, in any of the app's
    /// logs. Throws when one of the other logs fails verification: a damaged record of what
    /// already ran is no ground for running it again.
    package func successReceipt(for idempotencyKey: String) throws -> Receipt? {
        try refreshSiblings()
        return latestSuccess(for: idempotencyKey)
    }

    package func hasUnresolvedPending(for idempotencyKey: String) throws -> Bool {
        try refreshSiblings()
        return isPending(idempotencyKey)
    }

    private func latestSuccess(for key: String) -> Receipt? {
        ([successByKey[key]] + siblings.values.map { $0.success[key] }).compactMap { $0 }.max { $0.timestamp < $1.timestamp }
    }

    private func isPending(_ key: String) -> Bool {
        unresolvedPendingKeys.contains(key) || siblings.values.contains { $0.pending.contains(key) }
    }

    /// An exclusive lock on the folder's reservations, or -1 for a log that is not shared.
    /// Released when the descriptor closes.
    private func lockFamily() throws -> Int32 {
        guard shared else { return -1 }
        let path = url.deletingLastPathComponent().appending(path: "receipts.reserve.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else {
            if fd >= 0 { close(fd) }
            throw ErgonError.corruptReceiptLog("receipts.reserve.lock cannot be locked: \(String(cString: strerror(errno)))")
        }
        return fd
    }

    /// Read again every other log of the app that changed since the last look.
    private func refreshSiblings() throws {
        guard shared else { return }
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        var current: [String: Sibling] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        where Self.isAppLog(name) && name != url.lastPathComponent {
            let file = directory.appending(path: name)
            // A link is not followed: only regular files in this folder are the app's logs.
            guard let attributes = try? fm.attributesOfItem(atPath: file.path),
                attributes[.type] as? FileAttributeType == .typeRegular
            else { continue }
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = attributes[.modificationDate] as? Date
            if let known = siblings[name], known.size == size, known.modified == modified {
                current[name] = known
                continue
            }
            // The head first: its writer appends, then moves the head, so a head read before
            // the log is never ahead of it unless lines were removed.
            let head = Self.readHead(for: file)
            guard let loaded = try? Self.loadAndVerify(url: file).receipts else {
                throw ErgonError.corruptReceiptLog("\(name) fails verification: it was edited or lines were removed")
            }
            if let head, head.count > 0, loaded.count < head.count || loaded[head.count - 1].hash != head.lastHash {
                throw ErgonError.corruptReceiptLog("\(name) disagrees with its anchored head: trailing receipts were deleted or rewritten")
            }
            var sibling = Sibling(size: size, modified: modified)
            for receipt in loaded { Self.applyIndex(receipt, success: &sibling.success, pending: &sibling.pending) }
            current[name] = sibling
        }
        siblings = current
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
                  receipt.hash == Receipt.computeHash(of: receipt.body),
                  receipt.correlationIntact else {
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
