import Foundation

/// Why `ergon log` has nothing to show. Each message is one line that says what to do.
public enum LogError: Error, Equatable, CustomStringConvertible, LocalizedError {
    /// The folder is missing, or holds no `receipts.jsonl` or `receipts-*.jsonl`.
    case noLogs(directory: String)
    /// No app under Application Support has a receipt log, and no app was named.
    case noApps(searched: String)
    /// More than one app has a receipt log, and no app was named.
    case severalApps([String])
    /// A log file exists but cannot be read.
    case unreadable(file: String, reason: String)

    public var description: String {
        switch self {
        case let .noLogs(directory):
            return "No receipt log in \(directory). Build the app and call one of its tools through its MCP server, "
                + "or pass --dir with the folder that holds receipts.jsonl. " + Self.sandboxHint
        case let .noApps(searched):
            return "No app has an Ergon receipt log in \(searched). Build the app and call one of its tools "
                + "through its MCP server, or pass --dir with the folder that holds receipts.jsonl. " + Self.sandboxHint
        case let .severalApps(names):
            return "Several apps have receipt logs: \(names.joined(separator: ", ")). Run ergon log <app>."
        case let .unreadable(file, reason):
            return "Cannot read \(file): \(reason)"
        }
    }

    /// A signed, sandboxed app writes inside its container, which `ergon log` does not search.
    static let sandboxHint = "A signed app in the App Sandbox keeps it in "
        + "~/Library/Containers/<bundle id>/Data/Library/Application Support/<app>/Ergon."

    public var errorDescription: String? { description }
}

public enum ReceiptLogReader {
    /// The folder name the MCP server derives from an app name: letters, numbers, `-` and `_`
    /// only, and `App` when nothing is left. Same rule as `receiptsURL(for:in:)` in ErgonMCP.
    public static func safeName(_ app: String) -> String {
        let safe = app.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return safe.isEmpty ? "App" : safe
    }

    /// The receipt folder for an app. An explicit `override` (from `--dir`) wins, then
    /// `$ERGON_RECEIPTS_DIR`, then `<home>/Library/Application Support/<safe name>/Ergon`.
    /// A sandboxed app keeps its log inside its container instead, so it needs `override`.
    public static func directory(app: String, override: String?, environment: [String: String], home: URL) -> URL {
        if let override, !override.isEmpty {
            return URL(filePath: override, directoryHint: .isDirectory)
        }
        if let env = environment["ERGON_RECEIPTS_DIR"], !env.isEmpty {
            return URL(filePath: env, directoryHint: .isDirectory)
        }
        return applicationSupport(home).appending(path: safeName(app), directoryHint: .isDirectory)
            .appending(path: "Ergon", directoryHint: .isDirectory)
    }

    /// App folders under `<home>/Library/Application Support` that hold an `Ergon/receipts*.jsonl`,
    /// in Finder order. Each name works as the `app` argument of ``directory(app:override:environment:home:)``.
    public static func apps(home: URL) -> [String] {
        let base = applicationSupport(home)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return names
            .filter { !logFiles(in: base.appending(path: $0).appending(path: "Ergon")).isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Reads and verifies `receipts.jsonl` and every `receipts-*.jsonl` in the folder.
    /// A broken chain is reported in ``FileStatus/chain``, not thrown: the receipts before the
    /// break still come back. Throws ``LogError`` when there is no log to read.
    public static func read(directory: URL) throws -> LogReport {
        let files = logFiles(in: directory)
        guard !files.isEmpty else { throw LogError.noLogs(directory: directory.path) }
        var statuses: [FileStatus] = []
        var merged: [(entry: LogEntry, file: Int, index: Int)] = []
        for (fileIndex, url) in files.enumerated() {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw LogError.unreadable(file: url.path, reason: error.localizedDescription)
            }
            let head = (try? Data(contentsOf: url.appendingPathExtension("head")))
                .flatMap { try? JSONDecoder().decode(MirrorHead.self, from: $0) }
            let parsed = parse(data, head: head)
            statuses.append(FileStatus(name: url.lastPathComponent, receipts: parsed.receipts.count,
                                       chain: parsed.chain, ignoredTornLine: parsed.ignoredTornLine))
            for (index, entry) in Summarizer.entries(parsed.receipts, file: url.lastPathComponent).enumerated() {
                merged.append((entry, fileIndex, index))
            }
        }
        merged.sort { ($0.entry.time, $0.file, $0.index) < ($1.entry.time, $1.file, $1.index) }
        return LogReport(directory: directory.path, files: statuses, entries: merged.map(\.entry))
    }

    struct Parsed {
        var receipts: [MirrorReceipt]
        var chain: ChainStatus
        var ignoredTornLine: Bool
    }

    /// Same rules as `ReceiptStore.loadAndVerify` and its head check, except that a break stops
    /// reading instead of throwing, so the prefix before it is kept.
    static func parse(_ data: Data, head: MirrorHead?) -> Parsed {
        var receipts: [MirrorReceipt] = []
        var expectedPrev = MirrorReceipt.genesisHash
        var offset = data.startIndex
        var line = 1
        var torn = false
        while offset < data.endIndex {
            guard let newline = data[offset...].firstIndex(of: 0x0A) else {
                torn = true
                break
            }
            let reason: String?
            if let receipt = try? MirrorReceipt.decoder.decode(MirrorReceipt.self, from: data[offset..<newline]) {
                if receipt.hash != MirrorReceipt.computeHash(of: receipt.body) {
                    reason = "it was edited, its hash does not match its contents"
                } else if !receipt.correlationIntact {
                    reason = "it was edited, its correlation id does not match its receipt id"
                } else if receipt.prevHash != expectedPrev {
                    reason = line == 1 ? "it does not start the chain" : "it does not link to line \(line - 1)"
                } else {
                    reason = nil
                    expectedPrev = receipt.hash
                    receipts.append(receipt)
                }
            } else {
                reason = "it does not decode as a receipt"
            }
            if let reason {
                return Parsed(receipts: receipts, chain: .broken(line: line, reason: reason), ignoredTornLine: false)
            }
            offset = data.index(after: newline)
            line += 1
        }
        var chain = ChainStatus.verified
        // A head behind the log is normal (it is written after the append). Ahead, or naming a
        // different receipt, means the tail was deleted or rewritten.
        if let head, head.count > 0,
           head.count > receipts.count || receipts[head.count - 1].hash != head.lastHash {
            chain = .headMismatch(anchored: head.count, found: receipts.count)
        }
        return Parsed(receipts: receipts, chain: chain, ignoredTornLine: torn)
    }

    /// `receipts.jsonl` first, then `receipts-*.jsonl` in Finder order. Regular files only.
    static func logFiles(in directory: URL) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        let logs = names.filter { name in
            guard name == "receipts.jsonl" || (name.hasPrefix("receipts-") && name.hasSuffix(".jsonl")) else {
                return false
            }
            // Not followed: a link, a pipe or a folder under a log's name is not a log. The app
            // writes this folder, and the store ignores the same things.
            var info = stat()
            return lstat(directory.appending(path: name).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
        return logs
            .sorted { lhs, rhs in
                if (lhs == "receipts.jsonl") != (rhs == "receipts.jsonl") { return lhs == "receipts.jsonl" }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            .map { directory.appending(path: $0, directoryHint: .notDirectory) }
    }

    private static func applicationSupport(_ home: URL) -> URL {
        home.appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: "Application Support", directoryHint: .isDirectory)
    }
}
