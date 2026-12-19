import ErgonCore
import Foundation

/// An AI client whose config file can hold an entry for this app.
enum AIClient: String, CaseIterable, Sendable, Identifiable {
    case codex, claudeDesktop, claudeCode, cursor

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        }
    }

    /// Claude Code rewrites its own state file while it runs, so the panel only reads it and
    /// hands the user the `claude mcp add` command instead of editing the file.
    var editable: Bool { self != .claudeCode }
}

/// Where this app stands in one client's config.
enum ClientStatus: Equatable, Sendable {
    /// The client's folder is not on this Mac.
    case notInstalled
    case notAdded
    /// An entry under `name` starts this app.
    case added(name: String)
    /// An entry with this app's name starts something else, usually an older copy of the app.
    case outdated(name: String)
    /// The config exists but cannot be read or understood. The text says why, for the user.
    case unreadable(String)
}

/// Reads and edits the client configs under one home folder, for one app.
///
/// Every write keeps a timestamped copy of the file as it was, changes only this app's entry,
/// follows a symlinked config to its target, and keeps the file's permissions.
struct ClientConfigStore: Sendable {
    enum Failure: Error, Equatable, LocalizedError {
        case notEditable(String)
        case unsupportedLayout(String)
        case cannotWrite(String)

        var errorDescription: String? {
            switch self {
            case .notEditable(let text), .unsupportedLayout(let text), .cannotWrite(let text): text
            }
        }
    }

    /// The user's real home folder.
    var home: URL
    var environment: [String: String]
    /// The app executable that clients launch with `mcp`.
    var executable: String
    /// The entry name: the app's name in kebab case.
    var entryName: String
    /// A sandboxed app cannot see the user's client configs. The panel then offers setup text.
    var sandboxed: Bool
    var now: @Sendable () -> Date = { Date() }

    static let arguments = ["mcp"]

    init(
        appName: String, executable: String, home: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.home = home ?? Self.realHome()
        self.environment = environment
        self.executable = executable
        entryName = Self.entryName(for: appName)
        sandboxed = environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// The account's home folder, also inside a sandbox, where `NSHomeDirectory` is the container.
    static func realHome() -> URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(filePath: String(cString: directory), directoryHint: .isDirectory)
        }
        return URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
    }

    /// Kebab case, at most 32 of `a-z 0-9 _ -`. The same rule as `clientConfigName` in the
    /// `ergon` CLI, so the panel and `ergon connect` agree on one entry per app.
    static func entryName(for app: String) -> String {
        let characters = Array(app)
        var spaced = ""
        for (index, character) in characters.enumerated() {
            if character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if previous.isLowercase || previous.isNumber || (previous.isUppercase && next?.isLowercase == true) {
                    spaced.append("-")
                }
            }
            spaced.append(character)
        }
        var folded = ""
        for scalar in spaced.lowercased().unicodeScalars {
            let allowed =
                (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "_" || scalar == "-"
            if allowed { folded.unicodeScalars.append(scalar) } else if !folded.hasSuffix("-") { folded.append("-") }
        }
        var name = String(
            folded.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-").prefix(32))
        while name.hasSuffix("-") { name.removeLast() }
        while let first = name.first, first == "_" { name.removeFirst() }
        return name.isEmpty ? "app" : name
    }

    /// The folder whose presence means the client is installed, and its config file.
    func location(_ client: AIClient) -> (folder: URL, file: URL) {
        switch client {
        case .codex:
            let folder =
                environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
                ?? home.appending(path: ".codex", directoryHint: .isDirectory)
            return (folder, folder.appending(path: "config.toml"))
        case .claudeDesktop:
            let folder = home.appending(path: "Library/Application Support/Claude", directoryHint: .isDirectory)
            return (folder, folder.appending(path: "claude_desktop_config.json"))
        case .claudeCode:
            return (home.appending(path: ".claude", directoryHint: .isDirectory), home.appending(path: ".claude.json"))
        case .cursor:
            let folder = home.appending(path: ".cursor", directoryHint: .isDirectory)
            return (folder, folder.appending(path: "mcp.json"))
        }
    }

    func status(_ client: AIClient) -> ClientStatus {
        let (folder, file) = location(client)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return .notInstalled }
        guard FileManager.default.fileExists(atPath: file.path) else { return .notAdded }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            return .unreadable(L("%@ cannot be read, so this panel cannot change it. Use Copy Setup and add the text yourself.", file.lastPathComponent))
        }
        let servers: [String: (command: String?, args: [String])]
        if client == .codex {
            servers = TOMLEdit.servers(in: text).mapValues { ($0.command, $0.args) }
        } else {
            guard let parsed = try? JSONEdit.servers(in: text) else {
                return .unreadable(L("%@ is not valid JSON, so this panel will not change it. Fix the file, or use Copy Setup and add the text yourself.", file.lastPathComponent))
            }
            servers = parsed
        }
        let ours = servers.filter { isThisApp($0.value.command, $0.value.args) }.keys.sorted()
        if let name = ours.first(where: { $0 == entryName }) ?? ours.first { return .added(name: name) }
        return servers[entryName] == nil ? .notAdded : .outdated(name: entryName)
    }

    /// Add this app to the client, or repoint an outdated entry. Returns the backup, if the
    /// config existed before.
    @discardableResult
    func add(_ client: AIClient) throws -> URL? {
        try edit(client) { text in
            if client == .codex {
                do {
                    return try TOMLEdit.setting(entryName, command: executable, args: Self.arguments, in: text)
                } catch TOMLEdit.Failure.unsupportedLayout {
                    throw Failure.unsupportedLayout(
                        L("config.toml lists its MCP servers in a form this panel does not edit. Use the setup text instead."))
                }
            }
            return try JSONEdit.setting(entryName, command: executable, args: Self.arguments, in: text)
        }
    }

    /// Remove every entry that starts this app, and an outdated entry under its name.
    @discardableResult
    func remove(_ client: AIClient) throws -> URL? {
        try edit(client) { text in
            if client == .codex {
                var result = text
                for (name, server) in TOMLEdit.servers(in: text)
                where name == entryName || isThisApp(server.command, server.args) {
                    result = try TOMLEdit.removing(name, from: result)
                }
                return result
            }
            var result = text
            for (name, server) in try JSONEdit.servers(in: text)
            where name == entryName || isThisApp(server.command, server.args) {
                result = try JSONEdit.removing(name, from: result)
            }
            return result
        }
    }

    /// What the user can paste or run themselves, when the panel does not edit the file.
    func setupText(_ client: AIClient) -> String {
        switch client {
        case .codex:
            return "[mcp_servers.\(entryName)]\ncommand = \(TOMLEdit.quoted(executable))\nargs = [\"mcp\"]\n"
        case .claudeCode:
            return "claude mcp add --scope user \(entryName) -- \(shellQuoted(executable)) mcp"
        case .claudeDesktop, .cursor:
            return "\"\(entryName)\": { \"command\": \(JSONEdit.quoted(executable)), \"args\": [\"mcp\"] }"
        }
    }

    // MARK: - Internals

    private func isThisApp(_ command: String?, _ args: [String]) -> Bool {
        guard let command, args == Self.arguments else { return false }
        return Self.resolved(command) == Self.resolved(executable)
    }

    private static func resolved(_ path: String) -> String {
        URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func edit(_ client: AIClient, _ change: (String) throws -> String) throws -> URL? {
        guard client.editable, !sandboxed else {
            throw Failure.notEditable(L("%@ is set up with the setup text, not from this panel.", client.displayName))
        }
        let (folder, link) = location(client)
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else {
            throw Failure.cannotWrite(L("%@ is not installed on this Mac.", client.displayName))
        }
        // A config kept in a dotfiles folder is a symlink. Edit its target, keep the link.
        let file = link.resolvingSymlinksInPath()
        let existed = manager.fileExists(atPath: file.path)
        let original: String
        if existed {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                throw Failure.cannotWrite(L("%@ cannot be read, so this panel cannot change it. Use Copy Setup and add the text yourself.", file.lastPathComponent))
            }
            original = text
        } else {
            original = ""
        }
        let updated: String
        do {
            updated = try change(original)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.cannotWrite(
                L("%@ could not be changed safely, so it was left as it is. Use Copy Setup and add the text yourself.", file.lastPathComponent))
        }
        guard updated != original else { return nil }
        var backup: URL?
        do {
            if existed {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let copy = file.deletingLastPathComponent().appending(
                    path: "\(file.lastPathComponent).ergon-backup-\(formatter.string(from: now()))")
                try? manager.removeItem(at: copy)
                try manager.copyItem(at: file, to: copy)
                backup = copy
            }
            let permissions = (try? manager.attributesOfItem(atPath: file.path))?[.posixPermissions]
            try Data(updated.utf8).write(to: file, options: .atomic)
            try? manager.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: file.path)
        } catch {
            throw Failure.cannotWrite(L("%1$@ could not be written. %2$@", file.lastPathComponent, error.localizedDescription))
        }
        return backup
    }
}
