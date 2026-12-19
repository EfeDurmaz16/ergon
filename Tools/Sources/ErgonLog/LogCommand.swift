import Foundation

/// What `ergon log [app] [--dir <folder>] [--limit <n>] [--json]` and its filters do, minus argument parsing
/// and printing.
public enum LogCommand {
    public struct Output: Sendable, Equatable {
        /// Ready to print to stdout.
        public var text: String
        /// False when any file's chain is broken or disagrees with its head. A caller can exit
        /// non-zero on it.
        public var verified: Bool
    }

    /// Finds the folder, reads it and renders it.
    ///
    /// The folder is `directory` when given, else `$ERGON_RECEIPTS_DIR`, else the app's folder
    /// under `<home>/Library/Application Support`. With no `app`, the only app that has a log is
    /// used; none or several is a ``LogError``.
    public static func run(
        app: String?, directory: String? = nil, limit: Int? = nil, json: Bool = false, filter: LogFilter = LogFilter(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeZone: TimeZone = .current
    ) throws -> Output {
        let folder = try resolve(app: app, directory: directory, environment: environment, home: home)
        var report = try ReceiptLogReader.read(directory: folder)
        // The chain is checked over the whole log. The filter only chooses what is shown.
        let all = report.entries.count
        report.entries = report.entries.filter(filter.matches)
        let text = json
            ? try LogRenderer.json(report, limit: limit)
            : LogRenderer.table(report, limit: limit, timeZone: timeZone, filteredFrom: filter.isEmpty ? nil : all)
        return Output(text: text, verified: report.verified)
    }

    public static func resolve(app: String?, directory: String?, environment: [String: String], home: URL) throws -> URL {
        if let app {
            return ReceiptLogReader.directory(app: app, override: directory, environment: environment, home: home)
        }
        let explicit = [directory, environment["ERGON_RECEIPTS_DIR"]].compactMap { $0 }.contains { !$0.isEmpty }
        if explicit {
            return ReceiptLogReader.directory(app: "", override: directory, environment: environment, home: home)
        }
        let apps = ReceiptLogReader.apps(home: home)
        switch apps.count {
        case 0:
            throw LogError.noApps(searched: home.appending(path: "Library/Application Support").path)
        case 1:
            return ReceiptLogReader.directory(app: apps[0], override: nil, environment: environment, home: home)
        default:
            throw LogError.severalApps(apps)
        }
    }
}
