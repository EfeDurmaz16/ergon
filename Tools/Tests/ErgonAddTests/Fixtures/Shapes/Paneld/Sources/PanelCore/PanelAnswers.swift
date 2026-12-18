import Foundation

/// What an AI client may ask Paneld, bound with `ergon add`. Each call runs one Paneld command in the
/// running app, the way `panelctl` does over its socket.
public enum PanelAnswers {
    public struct CommandFailed: LocalizedError {
        public var errorDescription: String?
    }

    /// Every pane Paneld manages, as the JSON that `panelctl list-panes --json` prints.
    public static func listPanes() async throws -> String {
        try await run(["list-panes", "--json"])
    }

    /// The workspace and pane that have focus, as `panelctl focused` prints them.
    public static func focused() async throws -> String {
        try await run(["focused"])
    }

    /// Switches to a workspace by name, like `panelctl workspace <name>`.
    public static func focusWorkspace(name: String) async throws -> String {
        try await run(["workspace", name])
    }

    /// Focuses one pane by the id that listPanes returned, like `panelctl focus --pane-id <id>`.
    public static func focusPane(id: Int) async throws -> String {
        try await run(["focus", "--pane-id", String(id)])
    }

    @MainActor private static func run(_ args: [String]) async throws -> String {
        switch parseCommand(args) {
        case .help(let help): return help
        case .failure(let message): throw CommandFailed(errorDescription: message)
        case .command(let command):
            let result = await command.run()
            guard result.exitCode == 0 else { throw CommandFailed(errorDescription: result.stderr.joined(separator: "\n")) }
            return result.stdout.joined(separator: "\n")
        }
    }
}
