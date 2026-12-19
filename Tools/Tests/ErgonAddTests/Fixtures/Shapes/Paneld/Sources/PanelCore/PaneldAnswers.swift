import Foundation

/// What an AI client may ask Paneld. Each function is bound with `ergon add` and reaches an
/// object the app already keeps, so it answers from the running app.
public enum PaneldAnswers {
    /// The app has not finished starting.
    struct NotReady: Error, CustomStringConvertible {
        var description: String { "Paneld is not ready yet. Try again in a moment." }
    }

    /// A name the app does not have.
    struct UnknownName: Error, CustomStringConvertible {
        var name: String
        var description: String { "Paneld has nothing named \(name)." }
    }

    /// What a command said when it failed.
    struct CommandFailed: LocalizedError {
        var errorDescription: String?
    }

    /// Parses the words and runs the command in this process, the way the app's command server does.
    @MainActor private static func runCommand(_ words: [String]) async throws -> String {
        // Hand edit: this body. `ergon facade` leaves it as the one marked spot.
        switch parseCommand(words) {
        case .help(let help): return help
        case .failure(let message): throw CommandFailed(errorDescription: message)
        case .command(let command):
            let result = await command.run()
            guard result.exitCode == 0 else { throw CommandFailed(errorDescription: result.stderr.joined(separator: "\n")) }
            return result.stdout.joined(separator: "\n")
        }
    }

    /// Every pane Paneld manages, as the JSON that `panelctl list-panes --json` prints.
    @MainActor public static func listPanes() async throws -> String {
        try await runCommand(["list-panes", "--json"])  // Hand edit: --json added.
    }

    /// The workspace and pane that have focus, as `panelctl focused` prints them.
    @MainActor public static func focused() async throws -> String {
        try await runCommand(["focused"])
    }

    /// Switches to a workspace by name, like `panelctl workspace <name>`. Returns before the result can be seen: call focused afterwards to check.
    @MainActor public static func focusWorkspace(name: String) async throws -> String {
        try await runCommand(["workspace", name])  // Hand edit: this command takes the name bare, not as --name.
    }

    /// Focuses one pane by the id that listPanes returned, like `panelctl focus --pane-id <id>`. Returns before the result can be seen: call focused afterwards to check.
    @MainActor public static func focusPane(paneId: Int) async throws -> String {
        try await runCommand(["focus", "--pane-id", String(describing: paneId)])
    }
}
