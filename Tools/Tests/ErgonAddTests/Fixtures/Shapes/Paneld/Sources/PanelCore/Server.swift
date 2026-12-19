import Foundation
import Network

/// What the command line client sends and gets back, one JSON object each way.
public struct ClientRequest: Codable, Sendable {
    public var args: [String]
    public init(args: [String]) { self.args = args }
}

public struct ServerAnswer: Codable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
}

/// Where the app listens for `panelctl`. PANELD_SOCKET moves it, for tests.
public func commandSocketPath() -> String {
    ProcessInfo.processInfo.environment["PANELD_SOCKET"] ?? NSTemporaryDirectory() + "paneld-\(getuid()).sock"
}

@MainActor private var listener: NWListener?

@MainActor func startCommandServer() throws {
    let path = commandSocketPath()
    unlink(path)
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .unix(path: path)
    let server = try NWListener(using: parameters)
    server.newConnectionHandler = { connection in
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            guard let data, let request = try? JSONDecoder().decode(ClientRequest.self, from: data) else { return connection.cancel() }
            Task { @MainActor in
                let answer = await answerToClient(request)
                connection.send(content: try? JSONEncoder().encode(answer), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
    server.start(queue: .main)
    listener = server
}

@MainActor private func answerToClient(_ request: ClientRequest) async -> ServerAnswer {
    switch parseCommand(request.args) {
    case .help(let help): return ServerAnswer(exitCode: 0, stdout: help, stderr: "")
    case .failure(let message): return ServerAnswer(exitCode: 2, stdout: "", stderr: message)
    case .command(let command):
        let result = await command.run()
        return ServerAnswer(exitCode: result.exitCode, stdout: result.stdout.joined(separator: "\n"), stderr: result.stderr.joined(separator: "\n"))
    }
}

/// Everything a launch of the app sets up.
@MainActor public func initPanelCore(panes: Int = 4, commandServer: Bool = true) {
    Tree.shared.load(panes: panes)
    if commandServer { try? startCommandServer() }
}
