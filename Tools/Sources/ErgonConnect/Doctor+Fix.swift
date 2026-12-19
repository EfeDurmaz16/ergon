import Foundation

/// One finding's mechanical fix: a command `ergon doctor --fix` may run after showing it.
public struct Repair: Codable, Sendable, Equatable {
    /// The finding ids this command resolves.
    public var findings: [String]
    /// The program and its arguments. `ergon` first means this ergon itself.
    public var command: [String]
    /// The command edits an AI client's own config file, so it needs `--clients` as well.
    public var writesClientConfig: Bool

    /// The command as a line to read or paste.
    public var line: String {
        command.map { $0.contains(" ") || $0.isEmpty ? "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" : $0 }.joined(separator: " ")
    }
}

public enum DoctorFix {
    /// The states a command can fix without a decision from the developer. Everything else in
    /// `Doctor.knownIDs` needs code, a choice (read or write, a grant for writes, another
    /// dependency) or the app's own settings, and stays a line of advice.
    public static let fixableIDs = [
        "generated_stale", "xcode_not_linked", "mark_not_added", "mcp_check_failed", "app_not_built", "tools_mismatch",
        "socket_folder_unsafe", "catalog_not_registered", "sandbox_catalog_register", "catalog_not_allowed", "catalog_command_changed",
        "client_entry_missing", "client_entry_broken", "client_entry_other_build",
    ]

    /// The repairs for `findings`, in the order they must run: sources, build, catalog, clients.
    /// Client repairs are left out unless `clients` is true. `skipped` holds the ones left out.
    public static func plan(_ findings: [Finding], project: String, clients: Bool, binary: String? = nil) -> (repairs: [Repair], skipped: [Repair]) {
        var ordered: [(rank: Int, repair: Repair)] = []
        func add(_ rank: Int, _ finding: Finding, _ command: [String], client: Bool = false) {
            if let index = ordered.firstIndex(where: { $0.repair.command == command }) {
                ordered[index].repair.findings.append(finding.id)
            } else {
                ordered.append((rank, Repair(findings: [finding.id], command: command, writesClientConfig: client)))
            }
        }
        /// The rest of a fix line that is exactly `<prefix><one value>`, such as a path with spaces.
        func value(_ finding: Finding, after prefix: String) -> String? {
            guard let fix = finding.fix, fix.hasPrefix(prefix) else { return nil }
            let rest = String(fix.dropFirst(prefix.count))
            return rest.isEmpty || rest.contains("<") ? nil : rest
        }
        for finding in findings where finding.status == .failure || finding.status == .warning {
            switch finding.id {
            case "mark_not_added":
                add(0, finding, ["ergon", "add", "--marked", "--project", project])
            case "generated_stale", "xcode_not_linked":
                add(1, finding, ["ergon", "generate", "--project", project])
            case "mcp_check_failed":
                add(1, finding, ["ergon", "generate", "--project", project])
                add(2, finding, ["ergon", "build", "--project", project])
            case "app_not_built", "tools_mismatch":
                add(2, finding, ["ergon", "build", "--project", project])
            case "socket_folder_unsafe":
                if let folder = value(finding, after: "chmod 700 ") { add(3, finding, ["/bin/chmod", "700", folder]) }
            case "catalog_not_registered", "sandbox_catalog_register":
                if let binary = value(finding, after: "ergon catalog register ") { add(4, finding, ["ergon", "catalog", "register", binary]) }
            case "catalog_not_allowed":
                // Reads only: a grant for writes is the developer's decision, never a repair.
                if let id = value(finding, after: "ergon catalog allow "), !id.contains(" ") { add(5, finding, ["ergon", "catalog", "allow", id]) }
            case "catalog_command_changed":
                // Accepts the new copy and keeps every grant as it was, so nothing is widened.
                if let id = value(finding, after: "ergon catalog accept "), !id.contains(" ") { add(5, finding, ["ergon", "catalog", "accept", id]) }
            case "client_entry_missing", "client_entry_broken", "client_entry_other_build":
                if let fix = finding.fix, fix.hasPrefix("ergon connect ") {
                    // Only the per-app entry is about this project; the catalog entry takes no project.
                    let words = fix.split(separator: " ").map(String.init)
                    // The entry must start the build that was checked, not the default one.
                    let perApp = words.contains("--per-app") ? ["--project", project] + (binary.map { ["--binary", $0] } ?? []) : []
                    add(6, finding, words + perApp, client: true)
                }
            default:
                break
            }
        }
        let all = ordered.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.repair)
        return (all.filter { clients || !$0.writesClientConfig }, all.filter { !clients && $0.writesClientConfig })
    }
}
