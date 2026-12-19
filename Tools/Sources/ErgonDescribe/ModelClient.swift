import ErgonScan
import Foundation

/// Something that answers one prompt with text: the developer's own Codex or Claude Code
/// command line tool, on the login it already has. Ergon holds no key and calls no API itself.
public protocol ModelClient: Sendable {
    /// Shown to the developer, such as `codex`.
    var name: String { get }
    /// nil when the client can be used now; otherwise what to do about it, in one sentence.
    func unavailable() -> String?
    /// The model's reply to `prompt`. Throws ``ModelClientError`` when the client fails.
    func complete(_ prompt: String) throws -> String
}

public struct ModelClientError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// A command line client run once per prompt, with the prompt on standard input.
///
/// Both clients are run in an empty temporary folder with their tools off or read-only, so a
/// reply is text and nothing else: the model is given the source text in the prompt and has no
/// way to read the project, run a command or reach an MCP server.
public struct CLIModelClient: ModelClient {
    public enum Kind: String, Sendable, CaseIterable { case codex, claude }

    public let kind: Kind
    /// The executable, nil when none was found on PATH.
    public let executable: URL?
    public var timeout: TimeInterval = 180

    public var name: String { kind.rawValue }

    public init(_ kind: Kind, executable: URL? = nil, path: String? = ProcessInfo.processInfo.environment["PATH"]) {
        self.kind = kind
        self.executable = executable ?? Self.find(kind.rawValue, path: path)
    }

    static func find(_ name: String, path: String?) -> URL? {
        for directory in (path ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// How to install and sign in, for the message when the client cannot be used.
    var signIn: String {
        switch kind {
        case .codex: return "Run `codex login` and sign in, then try again."
        case .claude: return "Run `claude auth login` and sign in, then try again."
        }
    }

    public func unavailable() -> String? {
        guard let executable else {
            return "No `\(name)` command was found on PATH. Install it and sign in, or pass --with \(kind == .codex ? "claude" : "codex")."
        }
        let status = kind == .codex ? ["login", "status"] : ["auth", "status"]
        guard let result = try? Self.run(executable, status, input: nil, in: nil, timeout: 20), result.status == 0 else {
            return "`\(name)` is not signed in. \(signIn)"
        }
        return nil
    }

    /// The arguments of one prompt. `reply` is the file Codex writes its last message to.
    func arguments(reply: URL) -> [String] {
        switch kind {
        case .codex:
            // No user config, so none of the developer's MCP servers start; the login is kept.
            // The read-only sandbox still lets a shell command read any file, so the tools that
            // could look outside the prompt are switched off.
            return ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config",
                    "--ignore-rules", "--color", "never"]
                + Self.codexToolsOff.flatMap { ["-c", "features.\($0)=false"] } + ["-o", reply.path, "-"]
        case .claude:
            return ["-p", "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--output-format", "text"]
        }
    }

    /// Codex features that let a run read files, run commands or reach other services.
    static let codexToolsOff = ["shell_tool", "apps", "plugins", "hooks", "browser_use", "computer_use"]

    public func complete(_ prompt: String) throws -> String {
        guard let executable else { throw ModelClientError(unavailable() ?? "No client.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-describe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reply = folder.appendingPathComponent("reply.txt")
        let result: (status: Int32, output: String, error: String)
        do {
            result = try Self.run(executable, arguments(reply: reply), input: prompt, in: folder, timeout: timeout)
        } catch {
            throw ModelClientError("`\(name)` could not be run: \(error.localizedDescription)")
        }
        guard result.status == 0 else {
            let last = result.error.split(separator: "\n").last.map(String.init) ?? "exit status \(result.status)"
            throw ModelClientError("`\(name)` failed: \(last.prefix(300)). If it is not signed in: \(signIn)")
        }
        let text = (kind == .codex ? (try? String(contentsOf: reply, encoding: .utf8)) : nil) ?? result.output
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelClientError("`\(name)` gave no reply.")
        }
        return text
    }

    struct TimedOut: LocalizedError { var errorDescription: String? { "it did not finish in time" } }

    /// Runs one process to its end and stops it if it outlives `timeout`, so nothing is left running.
    static func run(_ executable: URL, _ arguments: [String], input: String?, in folder: URL?, timeout: TimeInterval) throws
        -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = folder }
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let collected = Collected()
        let group = DispatchGroup()
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            group.enter()
            // Its own thread, not a shared queue: on a busy machine the queue's threads can all be
            // taken, and the output would then be read after this function gave up waiting.
            // Read piece by piece, so what arrived is kept even if a child holds the pipe open.
            let reader = Thread {
                var data = Data()
                while true {
                    let piece = pipe.fileHandleForReading.availableData
                    if piece.isEmpty { break }
                    data.append(piece)
                    collected.set(String(decoding: data, as: UTF8.self), isError: isError)
                }
                group.leave()
            }
            reader.stackSize = 1 << 18
            reader.start()
        }
        if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try? stdin.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.5)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw TimedOut()
        }
        process.waitUntilExit()
        // A child that outlives the process can hold the pipes open; do not wait on it for ever.
        _ = group.wait(timeout: .now() + 5)
        return (process.terminationStatus, collected.output, collected.error)
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var out = ""
        private var err = ""
        func set(_ text: String, isError: Bool) { lock.lock(); if isError { err = text } else { out = text }; lock.unlock() }
        var output: String { lock.lock(); defer { lock.unlock() }; return out }
        var error: String { lock.lock(); defer { lock.unlock() }; return err }
    }
}

/// Model calls cost the developer's own quota and their answers vary, so they never run
/// where nobody chose to run them.
public enum ModelUse {
    /// The reason model commands are refused here, nil when they may run.
    public static func refusal(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for name in ["CI", "GITHUB_ACTIONS", "GITLAB_CI", "BUILDKITE", "TF_BUILD", "XCS", "JENKINS_URL", "TEAMCITY_VERSION", "CIRCLECI", "TRAVIS"] {
            if let value = environment[name], !value.isEmpty, value != "0", value.lowercased() != "false" {
                return "This command asks a model and does not run in CI (\(name) is set). Run it on your own machine."
            }
        }
        return nil
    }

    /// `source` with every string literal that reads as a credential replaced, so a test token
    /// in a default argument or a body never leaves the machine.
    /// Text that is a credential by its shape alone, wherever it stands.
    private static let credentialShape = try! NSRegularExpression(
        pattern: #"(?:sk-|pk_live_|sk_live_|rk_live_|ghp_|gho_|ghu_|ghs_|github_pat_|xox[abpors]-|AKIA|ASIA|AIza|eyJ)[A-Za-z0-9_\-\.]{8,}|Bearer\s+[A-Za-z0-9_\-\.=]{6,}|://[^/\s:@"]+:[^/\s:@"]+@"#)

    public static func redacted(_ source: String) -> String {
        // Every stretch between quotes is checked whole, and every word everywhere (code,
        // comments, multi-line literals, a literal cut off by the end of its line, a literal
        // nested in an interpolation) is checked alone. Control characters are dropped, so the
        // text shown before sending is the text that is sent.
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let clean = String(String.UnicodeScalarView(line.unicodeScalars.filter { $0 == "\t" || !($0.properties.generalCategory == .control) }))
            return clean.components(separatedBy: "\"").enumerated().map { index, piece -> String in
                // Odd pieces sit between two quotes on this line.
                if index % 2 == 1, Descriptions.looksSecret(piece) { return "<redacted>" }
                let range = NSRange(piece.startIndex..., in: piece)
                return credentialShape.stringByReplacingMatches(in: piece, range: range, withTemplate: "<redacted>")
            }.joined(separator: "\"")
        }.joined(separator: "\n")
    }

    /// The first JSON object in a reply, which models often wrap in a code fence or a sentence.
    static func object(in reply: String) -> [String: Any]? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8))) as? [String: Any]
    }

    /// One line of printable text. Source text and model replies both pass through here before
    /// they are shown or stored.
    static func line(_ text: String, limit: Int) -> String {
        let flat = text.unicodeScalars.map { scalar -> Character in
            scalar == "\n" || scalar == "\t" || scalar == "\r" ? " " : Character(scalar)
        }
        // The same filter every description passes: nothing that draws nothing is kept.
        let kept = Descriptions.visible(String(flat))
        let collapsed = kept.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }
}
