import ErgonAdd
import Foundation

/// One planned edit of one client config. Nothing is written until `apply`.
public struct ConnectPlan: Sendable, Equatable {
    public enum Action: String, Sendable, Codable {
        /// The file does not exist yet.
        case create
        /// The file exists and gets a new entry.
        case add
        /// An entry of this name exists with another command or arguments.
        case update
        /// The entry is already there. Nothing to write.
        case unchanged
        /// The entry is taken out again.
        case remove
    }

    public var client: Client
    public var entry: ServerEntry
    /// The file that is written. A symlinked config resolves to its target.
    public var file: URL
    public var action: Action
    /// Exact bytes read at plan time. nil when the file did not exist.
    public var old: String?
    public var new: String
    /// For `remove`: the file held nothing but this entry, so it is deleted as it did not exist before.
    public var deletesFile = false
    /// For `remove`: adding the entry again gives the file back byte for byte, so the result is
    /// the file as it was before `ergon connect`. false when the entry was changed by hand since.
    public var restoresOriginal = true

    public var diff: String {
        // The diff header adds its own "a/" and "b/", so the leading slash is dropped.
        action == .unchanged ? "" : unifiedDiff(old: old, new: deletesFile ? nil : new, path: String(file.path(percentEncoded: false).drop(while: { $0 == "/" })))
    }
}

public struct ConnectResult: Sendable, Equatable {
    public var plan: ConnectPlan
    /// The copy of the file as it was. nil when nothing was written or the file was new.
    public var backup: URL?
}

public enum Connector {
    /// Reads the client's config and works out the edit. Throws when the file cannot be edited
    /// safely: not valid JSON, not readable, or the server is declared in a form left to the user.
    ///
    /// `codexLiveList` also turns on the Codex feature that lets an open session re-list tools
    /// when the catalog changes. It is ignored for other clients.
    public static func plan(_ client: Client, entry: ServerEntry, environment: ClientEnvironment,
                            codexLiveList: Bool = false) throws -> ConnectPlan {
        let file = environment.configFile(for: client).resolvingSymlinksInPath()
        let path = file.path(percentEncoded: false)
        var old: String?
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else { throw ConnectError("\(path) is a folder, not a file.") }
            guard let data = FileManager.default.contents(atPath: path) else { throw ConnectError("Cannot read \(path).") }
            guard let text = String(data: data, encoding: .utf8) else { throw ConnectError("\(path) is not UTF-8 text.") }
            old = text
        }
        // A catalog entry a person wrote by hand, such as the quickstart's `ergon-catalog`, is
        // the catalog entry: update it under its own name. A second one would list every tool twice.
        var entry = entry
        if entry.isCatalog, old != nil,
           let other = (try? servers(client, environment: environment))?.values
               .filter({ $0.isCatalog && $0.name != entry.name }).sorted(by: { $0.name < $1.name }).first,
           (try? servers(client, environment: environment))?[entry.name] == nil {
            entry.name = other.name
        }
        if let old { try refuseForeign(client, old, entry.name, path: path) }
        let new: String
        do {
            switch client.format {
            case .toml:
                let edited = try TOMLConfig.upsert(entry, in: old)
                new = codexLiveList ? TOMLConfig.enableFeature(TOMLConfig.liveListFeature, in: edited) : edited
            // Claude Code writes the transport of every entry; the others leave it out.
            case .json: new = try JSONConfig.upsert(entry, in: old, type: client == .claudeCode ? "stdio" : nil)
            }
        } catch let error as ConnectError {
            throw ConnectError("\(path): \(error.description) Nothing was changed. Fix the file, or move it aside and run this again.")
        }
        let action: ConnectPlan.Action = old == nil ? .create : new == old ? .unchanged : existing(client, old!, entry.name) ? .update : .add
        return ConnectPlan(client: client, entry: entry, file: file, action: action, old: old, new: new)
    }

    /// Works out how to take `entry` back out of the client's config. `unchanged` when the file
    /// or the entry is not there. The catalog entry is found under whatever name it has.
    public static func planRemoval(_ client: Client, entry: ServerEntry, environment: ClientEnvironment) throws -> ConnectPlan {
        let file = environment.configFile(for: client).resolvingSymlinksInPath()
        let path = file.path(percentEncoded: false)
        guard let data = FileManager.default.contents(atPath: path) else {
            return ConnectPlan(client: client, entry: entry, file: file, action: .unchanged, old: nil, new: "")
        }
        guard let old = String(data: data, encoding: .utf8) else { throw ConnectError("\(path) is not UTF-8 text.") }
        var entry = entry
        let present = try servers(client, environment: environment)
        if present[entry.name] == nil, entry.isCatalog,
           let other = present.values.filter(\.isCatalog).sorted(by: { $0.name < $1.name }).first {
            entry.name = other.name
        }
        try refuseForeign(client, old, entry.name, path: path)
        let removed: (text: String?, exact: Bool)?
        do {
            switch client.format {
            case .toml: removed = TOMLConfig.remove(entry.name, in: old)
            case .json: removed = try JSONConfig.remove(entry.name, in: old, type: client == .claudeCode ? "stdio" : nil)
            }
        } catch let error as ConnectError {
            throw ConnectError("\(path): \(error.description) Nothing was changed.")
        }
        guard let removed else { return ConnectPlan(client: client, entry: entry, file: file, action: .unchanged, old: old, new: old) }
        return ConnectPlan(client: client, entry: present[entry.name] ?? entry, file: file, action: .remove, old: old,
                           new: removed.text ?? "", deletesFile: removed.text == nil, restoresOriginal: removed.exact)
    }

    /// The stdio servers the client's config declares now. Empty when there is no file.
    public static func servers(_ client: Client, environment: ClientEnvironment) throws -> [String: ServerEntry] {
        let path = environment.configFile(for: client).path(percentEncoded: false)
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        let text = String(decoding: data, as: UTF8.self)
        switch client.format {
        case .toml: return TOMLConfig.servers(in: text)
        case .json:
            do { return try JSONConfig.servers(in: text) } catch let error as ConnectError {
                throw ConnectError("\(path): \(error.description)")
            }
        }
    }

    /// Throws when the file has an entry of this name that Ergon did not write. With --per-app
    /// an entry is named after the app, and a server of the user's own can carry that name.
    private static func refuseForeign(_ client: Client, _ text: String, _ name: String, path: String) throws {
        let present: Bool, current: ServerEntry?
        switch client.format {
        case .toml:
            present = TOMLConfig.tables(TOMLConfig.split(text)).contains { $0.path == [TOMLConfig.serversKey, name] }
            current = TOMLConfig.servers(in: text)[name]
        case .json:
            present = JSONConfig.hasMember(name, in: text)
            current = (try? JSONConfig.servers(in: text))?[name]
        }
        guard present, let refusal = ServerEntry.refusal(name: name, current: current) else { return }
        throw ConnectError("\(path): \(refusal.description) Nothing was changed.")
    }

    private static func existing(_ client: Client, _ text: String, _ name: String) -> Bool {
        switch client.format {
        case .toml: TOMLConfig.tables(TOMLConfig.split(text)).contains { $0.path == [TOMLConfig.serversKey, name] }
        case .json: (try? JSONConfig.servers(in: text)[name]) != nil
        }
    }

    /// Backs the file up, then replaces it in one rename. Refuses when the file changed since
    /// `plan` read it, so an edit the client made in between is never overwritten.
    public static func apply(_ plan: ConnectPlan, now: Date = Date()) throws -> ConnectResult {
        guard plan.action != .unchanged else { return ConnectResult(plan: plan, backup: nil) }
        let manager = FileManager.default
        let path = plan.file.path(percentEncoded: false)
        let current = manager.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
        guard current == plan.old else {
            throw ConnectError("\(path) changed while this was running. Nothing was written. Run the command again.")
        }
        let folder = plan.file.deletingLastPathComponent()
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var backup: URL?
            var mode: Any = 0o600
            if plan.old != nil {
                mode = (try manager.attributesOfItem(atPath: path))[.posixPermissions] ?? 0o600
                backup = try backupURL(for: plan.file, now: now)
                try manager.copyItem(at: plan.file, to: backup!)
            }
            if plan.deletesFile {
                try manager.removeItem(at: plan.file)
                return ConnectResult(plan: plan, backup: backup)
            }
            let temporary = folder.appending(path: ".\(plan.file.lastPathComponent).ergon-\(UUID().uuidString)")
            guard manager.createFile(atPath: temporary.path(percentEncoded: false), contents: Data(plan.new.utf8),
                                     attributes: [.posixPermissions: mode])
            else { throw ConnectError("Cannot write in \(folder.path(percentEncoded: false)).") }
            guard rename(temporary.path(percentEncoded: false), path) == 0 else {
                let reason = String(cString: strerror(errno))
                try? manager.removeItem(at: temporary)
                throw ConnectError("Cannot replace \(path): \(reason).")
            }
            return ConnectResult(plan: plan, backup: backup)
        } catch let error as ConnectError {
            throw error
        } catch {
            throw ConnectError("Cannot write \(path): \(error.localizedDescription) Nothing was changed.")
        }
    }

    /// `<file>.ergon-backup-<yyyyMMdd-HHmmss>` beside the file, with a counter when taken.
    static func backupURL(for file: URL, now: Date) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = file.lastPathComponent + ".ergon-backup-" + formatter.string(from: now)
        let folder = file.deletingLastPathComponent()
        for suffix in [""] + (2...99).map({ "-\($0)" }) {
            let candidate = folder.appending(path: base + suffix)
            if !FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
        }
        throw ConnectError("Too many backups of \(file.lastPathComponent) in the same second.")
    }
}
