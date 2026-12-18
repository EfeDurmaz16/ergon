import Foundation

struct CommandResult: Sendable {
    var exitCode: Int32 = 0
    var stdout: [String] = []
    var stderr: [String] = []
}

protocol Command: Sendable {
    @MainActor func run() async -> CommandResult
}

enum ParsedCommand {
    case command(any Command)
    case help(String)
    case failure(String)
}

/// The same parser the command line client's requests go through.
func parseCommand(_ args: [String]) -> ParsedCommand {
    switch args.first {
    case "list-panes": return .command(ListPanes(json: args.contains("--json")))
    case "focused": return .command(Focused())
    case "workspace":
        guard args.count == 2 else { return .failure("usage: workspace <name>") }
        return .command(FocusWorkspace(name: args[1]))
    case "focus":
        guard args.count == 3, args[1] == "--pane-id", let id = Int(args[2]) else { return .failure("usage: focus --pane-id <id>") }
        return .command(FocusPane(id: id))
    case "--help", nil: return .help("commands: list-panes [--json], focused, workspace <name>, focus --pane-id <id>")
    default: return .failure("unknown command \(args[0])")
    }
}

struct ListPanes: Command {
    let json: Bool

    func run() async -> CommandResult {
        let panes = Tree.shared.panes
        guard json else { return CommandResult(stdout: panes.map { "\($0.id) | \($0.app) | \($0.workspace)" }) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return CommandResult(stdout: [String(decoding: (try? encoder.encode(panes)) ?? Data("[]".utf8), as: UTF8.self)])
    }
}

struct Focused: Command {
    func run() async -> CommandResult {
        CommandResult(stdout: ["workspace \(Tree.shared.focusedWorkspace) pane \(Tree.shared.focusedPane.map(String.init) ?? "none")"])
    }
}

struct FocusWorkspace: Command {
    let name: String

    func run() async -> CommandResult {
        Tree.shared.focus(workspace: name) ? CommandResult() : CommandResult(exitCode: 1, stderr: ["No workspace named \(name)."])
    }
}

struct FocusPane: Command {
    let id: Int

    func run() async -> CommandResult {
        Tree.shared.focus(pane: id) ? CommandResult() : CommandResult(exitCode: 1, stderr: ["No pane with id \(id)."])
    }
}
