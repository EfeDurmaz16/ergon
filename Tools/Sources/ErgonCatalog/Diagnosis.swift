import ErgonVerify
import Foundation

/// What `ergon catalog status` and `ergon catalog doctor` show: every app with each client's
/// grant, and every way a grant the user made no longer does what it did, with the code a client
/// sees for it and the command that fixes it.
public struct CatalogReport: Equatable, Sendable {
    public struct GrantView: Equatable, Sendable {
        /// `*` for every client, or a client key.
        public var client: String
        /// Served tools by effect, sorted. Empty when the grant is for another command.
        public var reads: [String]
        public var writes: [String]
        public var paused: Bool
        /// False when the grant is for another command than the registered one.
        public var current: Bool
        /// Whether a write to the closed app opens it (`--launch`, still matching the entry).
        public var opensApp: Bool
    }

    public struct AppView: Equatable, Sendable {
        public var id: String
        public var name: String
        public var installed: Bool
        public var running: Bool
        public var tools: Int
        public var grants: [GrantView]
    }

    public struct Finding: Equatable, Sendable {
        public enum Severity: String, Sendable {
            /// Something the user allowed no longer works, or nothing is served.
            case problem
            /// Works as set, but worth knowing: a paused grant, an app nobody may use.
            case note
        }

        public var severity: Severity
        /// Stable name of the check, such as `command_changed`.
        public var kind: String
        public var app: String?
        public var client: String?
        public var tool: String?
        /// The `dev.ergon/error` code a client gets because of this, or nil when no call fails.
        public var code: String?
        public var message: String
        /// One command that fixes it, ready to paste.
        public var fix: String
    }

    public var catalog: String
    public var apps: [AppView]
    /// Client keys that hold a grant, `*` first.
    public var clients: [String]
    public var findings: [Finding]
    public var problems: Int { findings.filter { $0.severity == .problem }.count }

    public static func make(store: CatalogStore, open: Set<String>) -> CatalogReport {
        let catalog = store.directory.path(percentEncoded: false)
        let (entries, damaged) = store.scanEntries()
        var findings = damaged.map { file, problem in
            Finding(
                severity: .problem, kind: "entry_unreadable", app: nil, client: nil, tool: nil, code: nil,
                message: "\(problem) The other apps are not affected.",
                fix: "Open the app again so it registers, or remove the file: rm -- \(shellQuote(store.appsDirectory.appending(path: file.lastPathComponent).path(percentEncoded: false)))")
        }
        let list: AllowList
        do { list = try store.allowList() } catch {
            let file = store.directory.appending(path: "allowed.json").path(percentEncoded: false)
            findings.insert(Finding(
                severity: .problem, kind: "allowlist_unreadable", app: nil, client: nil, tool: nil,
                code: CatalogServer.ErrorCode.allowlistUnreadable,
                message: "allowed.json cannot be read, so no app is served to any client. \(error)",
                fix: "mv \(shellQuote(file)) \(shellQuote(file + ".damaged")) && ergon catalog allow <app-id>"), at: 0)
            let apps = entries.map {
                AppView(
                    id: $0.id, name: $0.name, installed: $0.isInstalled,
                    running: open.contains(RunningApps.resolved($0.command[0])), tools: $0.tools.count, grants: [])
            }
            return CatalogReport(catalog: catalog, apps: apps, clients: [], findings: findings)
        }

        var apps: [AppView] = []
        for entry in entries {
            var grants: [(String, Grant)] = list.apps[entry.id].map { [(AppStatus.anyClient, $0)] } ?? []
            for (client, byApp) in list.clients.sorted(by: { $0.key < $1.key }) {
                if let grant = byApp[entry.id] { grants.append((client, grant)) }
            }
            var views: [GrantView] = []
            for (client, grant) in grants {
                let current = grant.command == entry.command
                let served = current ? entry.tools.filter { grant.tools[$0.name] == $0.effect } : []
                views.append(GrantView(
                    client: client, reads: served.filter { $0.effect == .read }.map(\.name).sorted(),
                    writes: served.filter { $0.effect == .write }.map(\.name).sorted(), paused: grant.isPaused,
                    current: current, opensApp: current && grant.launch?.opensSameApp(as: entry.launchTarget) == true))
                findings += check(entry: entry, client: client, grant: grant)
            }
            if grants.isEmpty {
                findings.append(Finding(
                    severity: .note, kind: "not_allowed", app: entry.id, client: nil, tool: nil, code: CatalogServer.ErrorCode.unknownTool,
                    message: "\(entry.name) is registered, and no client may use it.",
                    fix: "ergon catalog allow \(entry.id)\(entry.tools.allSatisfy { $0.effect == .write } ? " --writes" : "")"))
            } else if !entry.isInstalled {
                findings.append(Finding(
                    severity: .problem, kind: "app_missing", app: entry.id, client: nil, tool: nil,
                    code: CatalogServer.ErrorCode.appMissing,
                    message: "\(entry.name) is not at \(entry.command[0]) any more: it was moved or deleted. Its tools are not listed.",
                    fix: "Open \(entry.name) from its new place so it registers, then allow it again; or ergon catalog deny \(entry.id)"))
            }
            apps.append(AppView(
                id: entry.id, name: entry.name, installed: entry.isInstalled,
                running: open.contains(RunningApps.resolved(entry.command[0])), tools: entry.tools.count, grants: views))
        }
        for id in CatalogPolicy.unregisteredGrants(entries: entries, list: list) {
            findings.append(Finding(
                severity: .problem, kind: "unregistered_grant", app: id, client: nil, tool: nil,
                code: CatalogServer.ErrorCode.unknownTool,
                message: "\(id) is allowed but not registered: the app was removed, or its entry is damaged.",
                fix: "ergon catalog deny \(id)"))
        }
        let clients = Set(list.apps.isEmpty ? [] : [AppStatus.anyClient]).union(list.clients.filter { !$0.value.isEmpty }.keys)
            .sorted { ($0 == AppStatus.anyClient ? "" : $0) < ($1 == AppStatus.anyClient ? "" : $1) }
        return CatalogReport(catalog: catalog, apps: apps, clients: clients, findings: findings)
    }

    /// The findings for one grant of a registered app.
    static func check(entry: AppEntry, client: String, grant: Grant) -> [Finding] {
        let who = client == AppStatus.anyClient ? "any client" : client
        let flag = client == AppStatus.anyClient ? "" : " --client \(client)"
        var found: [Finding] = []
        // `accept` keeps the grant as it is, so it cannot keep "opens the app for a write" for a
        // copy that registers no way to open it. Then the fix is a new grant without --launch.
        let launchLost = grant.launch != nil && entry.launchTarget == nil
        let lostText = " \(entry.name) registers no app bundle and live socket now, so `ergon catalog accept` cannot follow a grant that opens it for a write."
        let regrant = "ergon catalog allow \(entry.id)\(flag) --writes"
        if grant.command != entry.command {
            found.append(Finding(
                severity: .problem, kind: "command_changed", app: entry.id, client: client, tool: nil,
                code: CatalogServer.ErrorCode.commandChanged,
                message: "The grant for \(who) is for \(grant.command.joined(separator: " ")), but \(entry.name) now registers as \(entry.command.joined(separator: " ")). Nothing is served to \(who)."
                    + (launchLost ? lostText : ""),
                fix: launchLost ? regrant : "ergon catalog accept \(entry.id)\(flag)"))
            return found
        }
        if grant.isPaused {
            found.append(Finding(
                severity: .note, kind: "paused", app: entry.id, client: client, tool: nil,
                code: CatalogServer.ErrorCode.appPaused,
                message: "\(entry.name) is paused for \(who).", fix: "ergon catalog resume \(entry.id)\(flag)"))
        }
        for tool in entry.tools.sorted(by: { $0.name < $1.name }) {
            guard let granted = grant.tools[tool.name], granted != tool.effect else { continue }
            found.append(Finding(
                severity: .problem, kind: "effect_changed", app: entry.id, client: client, tool: tool.name,
                code: CatalogServer.ErrorCode.effectChanged,
                message: "\(entry.id)__\(tool.name) was allowed for \(who) as a \(granted.rawValue) and is now a \(tool.effect.rawValue). It is not served to \(who).",
                fix: "ergon catalog allow \(entry.id)\(flag) --only \(tool.name)"))
        }
        if let launch = grant.launch, !launch.opensSameApp(as: entry.launchTarget) {
            found.append(Finding(
                severity: .problem, kind: "launch_changed", app: entry.id, client: client, tool: nil,
                code: nil,
                message: "\(entry.name) registered with another bundle or app path, so a write for \(who) no longer opens it while it is closed."
                    + (launchLost ? lostText : ""),
                fix: launchLost ? regrant : "ergon catalog accept \(entry.id)\(flag)"))
        }
        return found
    }

    /// One shell word: kept as it is when it holds only safe characters, else single-quoted with
    /// each `'` closed, escaped and reopened. Inside single quotes the shell expands nothing.
    static func shellQuote(_ text: String) -> String {
        text.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) }
            ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - Output

extension CatalogReport {
    static func who(_ client: String) -> String { client == AppStatus.anyClient ? "any client" : client }

    static func summary(_ grant: GrantView) -> String {
        if !grant.current { return "allowed for another copy" }
        func count(_ n: Int, _ word: String) -> String? { n == 0 ? nil : "\(n) \(word)\(n == 1 ? "" : "s")" }
        var text = [count(grant.reads.count, "read"), count(grant.writes.count, "write")].compactMap { $0 }
            .joined(separator: ", ")
        if text.isEmpty { text = "nothing it still registers" }
        if grant.paused { text += ", paused" }
        if grant.opensApp { text += ", opens the app for a write" }
        return text
    }

    public func statusText() -> String {
        var lines = ["Catalog: \(catalog)"]
        if apps.isEmpty { lines.append("No apps registered. An app built with Ergon registers when it opens.") }
        for app in apps {
            let state = !app.installed ? "missing" : app.running ? "open" : "closed"
            lines.append("")
            lines.append("\(app.id)  \(app.name)  \(state), \(app.tools) tool\(app.tools == 1 ? "" : "s")")
            if app.grants.isEmpty { lines.append("  no client may use it") }
            let width = app.grants.map { Self.who($0.client).count }.max() ?? 0
            for grant in app.grants {
                let name = Self.who(grant.client)
                lines.append("  " + name + String(repeating: " ", count: width - name.count) + "  " + Self.summary(grant))
            }
        }
        lines.append("")
        lines.append("Clients with grants: " + (clients.isEmpty ? "none" : clients.map(Self.who).joined(separator: ", ")))
        let notes = findings.count - problems
        if findings.isEmpty {
            lines.append("No problems.")
        } else {
            let parts = [problems == 0 ? nil : "\(problems) problem\(problems == 1 ? "" : "s")",
                         notes == 0 ? nil : "\(notes) note\(notes == 1 ? "" : "s")"].compactMap { $0 }
            lines.append(parts.joined(separator: " and ") + ". Run `ergon catalog doctor` for the fixes.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func doctorText() -> String {
        var lines = ["Catalog: \(catalog)"]
        if findings.isEmpty {
            lines.append("No problems. Every grant serves what it says.")
            return lines.joined(separator: "\n") + "\n"
        }
        for finding in findings.sorted(by: { ($0.severity == .problem ? 0 : 1) < ($1.severity == .problem ? 0 : 1) }) {
            lines.append("")
            let code = finding.code.map { " (clients get \($0))" } ?? ""
            lines.append("\(finding.severity.rawValue): \(finding.message)\(code)")
            lines.append("  fix: \(finding.fix)")
        }
        lines.append("")
        lines.append("\(problems) problem\(problems == 1 ? "" : "s"), \(findings.count - problems) note\(findings.count - problems == 1 ? "" : "s").")
        return lines.joined(separator: "\n") + "\n"
    }

    func findingJSON(_ finding: Finding) -> JSON {
        func optional(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
        return [
            "severity": .string(finding.severity.rawValue), "kind": .string(finding.kind), "app": optional(finding.app),
            "client": optional(finding.client), "tool": optional(finding.tool), "code": optional(finding.code),
            "message": .string(finding.message), "fix": .string(finding.fix),
        ]
    }

    public func statusJSON() -> String {
        let apps: [JSON] = apps.map { app in
            [
                "id": .string(app.id), "name": .string(app.name), "installed": .bool(app.installed),
                "running": .bool(app.running), "tools": .integer(Int64(app.tools)),
                "grants": .array(app.grants.map { grant in
                    [
                        "client": .string(grant.client), "reads": .array(grant.reads.map(JSON.string)),
                        "writes": .array(grant.writes.map(JSON.string)), "paused": .bool(grant.paused),
                        "current": .bool(grant.current), "opensApp": .bool(grant.opensApp),
                    ]
                }),
            ]
        }
        let object: JSON = [
            "format": 1, "catalog": .string(catalog), "apps": .array(apps), "clients": .array(clients.map(JSON.string)),
            "problems": .integer(Int64(problems)), "notes": .integer(Int64(findings.count - problems)),
        ]
        return Self.pretty(object)
    }

    public func doctorJSON() -> String {
        let object: JSON = [
            "format": 1, "catalog": .string(catalog), "ok": .bool(problems == 0),
            "findings": .array(findings.map(findingJSON)),
        ]
        return Self.pretty(object)
    }

    static func pretty(_ object: JSON) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(object)) ?? Data("{}".utf8), as: UTF8.self)
    }
}
