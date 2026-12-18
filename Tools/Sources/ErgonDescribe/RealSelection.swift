import Foundation

/// The selection check with a real client: Codex is given the app's own MCP server and one
/// stored request, and the tools it actually calls are recorded in order.
///
/// What is kept apart from the developer's machine:
/// - The server runs with its own empty home, catalog and receipts folders, and with
///   `ERGON_LOCAL=1`, so it never reaches the open app. Writes stay listed and every call to one
///   fails inside the server: no approval prompt can appear, so none can be approved.
/// - Codex runs in an empty folder, read-only, without the developer's config (so none of their
///   own MCP servers start) and without its shell tool. Only its login is used.
/// - The run is stopped as soon as the wanted tool or any write is called, and after
///   ``callLimit`` calls. A model may look something up with another read first; that is
///   recorded, not counted as a miss.
public struct RealSelection: Sendable {
    public static let serverName = "app_under_test"

    public var codex: URL
    /// The server command line, such as `[".../Timesheet", "mcp"]`.
    public var command: [String]
    /// Extra variables for the server, on top of the isolated ones.
    public var extra: [String: String] = [:]
    public var timeout: TimeInterval = 240
    public static let callLimit = 6

    public init(codex: URL, command: [String]) { (self.codex, self.command) = (codex, command) }

    /// The folders one run uses, all under one temporary root that is removed afterwards.
    struct Folders {
        let root: URL
        var home: URL { root.appendingPathComponent("home") }
        var catalog: URL { root.appendingPathComponent("catalog") }
        var receipts: URL { root.appendingPathComponent("receipts") }
        var work: URL { root.appendingPathComponent("work") }

        static func create() throws -> Folders {
            let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let folders = Folders(root: base.appendingPathComponent("ergon-selection-\(UUID().uuidString)"))
            for url in [folders.home, folders.catalog, folders.receipts, folders.work] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            return folders
        }
    }

    func serverEnvironment(_ folders: Folders) -> [String: String] {
        extra.merging([
            "HOME": folders.home.path, "CFFIXED_USER_HOME": folders.home.path, "TMPDIR": folders.home.path,
            "ERGON_RECEIPTS_DIR": folders.receipts.path, "ERGON_CATALOG_DIR": folders.catalog.path,
            "ERGON_CATALOG_REGISTER": "0", "ERGON_LOCAL": "1",
        ]) { $1 }
    }

    static func toml(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    func arguments(_ folders: Folders) -> [String] {
        let server = "mcp_servers.\(Self.serverName)"
        let environment = serverEnvironment(folders).sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Self.toml($0.value))" }.joined(separator: ",")
        var arguments = ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral",
                         "--ignore-user-config", "--ignore-rules", "--color", "never"]
        for feature in ["shell_tool", "apps", "plugins", "hooks", "browser_use", "computer_use"] {
            arguments += ["-c", "features.\(feature)=false"]
        }
        arguments += ["-c", "\(server).command=\(Self.toml(command[0]))",
                      "-c", "\(server).args=[\(command.dropFirst().map(Self.toml).joined(separator: ","))]",
                      "-c", "\(server).env={\(environment)}", "-"]
        return arguments
    }

    /// What one line of `codex exec --json` says about a tool call to the server under test:
    /// the item's id and the tool's name, or nil when the line is about something else.
    static func toolCall(in line: String) -> (id: String, tool: String)? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let item = object["item"] as? [String: Any], item["type"] as? String == "mcp_tool_call",
              item["server"] as? String == serverName else { return nil }
        guard let tool = item["tool"] as? String else { return nil }
        return (item["id"] as? String ?? tool, tool)
    }

    static func turnEnded(_ line: String) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return false }
        return ["turn.completed", "turn.failed"].contains(object["type"] as? String ?? "")
    }

    /// The tools Codex calls for `request`, in order, up to and including `wanted` or the first
    /// of `writes`. Empty when its turn ends without a call.
    public func calls(for request: String, wanted: String, writes: Set<String>) throws -> [String] {
        let folders = try Folders.create()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let process = Process()
        process.executableURL = codex
        process.arguments = arguments(folders)
        process.currentDirectoryURL = folders.work
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let seen = Lines(stopAt: writes.union([wanted]))
        stdout.fileHandleForReading.readabilityHandler = { handle in seen.add(handle.availableData, isError: false) }
        stderr.fileHandleForReading.readabilityHandler = { handle in seen.add(handle.availableData, isError: true) }
        do { try process.run() } catch { throw ModelClientError("`codex` could not be run: \(error.localizedDescription)") }
        defer {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            Self.stop(process)
        }
        try? stdin.fileHandleForWriting.write(contentsOf: Data(request.utf8))
        try? stdin.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let (tools, done) = seen.state
            if done { return tools }
            if !process.isRunning {
                // Give the pipe a moment to deliver what the process wrote before it exited.
                Thread.sleep(forTimeInterval: 0.2)
                let (tools, done) = seen.state
                if done || process.terminationStatus == 0 { return tools }
                let last = seen.lastError ?? "exit status \(process.terminationStatus)"
                throw ModelClientError("`codex` failed: \(ModelUse.line(last, limit: 300))")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw ModelClientError("`codex` did not call a tool or finish within \(Int(timeout)) seconds.")
    }

    /// Ends the process and, as far as it can be reached, the server it started.
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    /// Lines of the event stream as they arrive.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()
        private var tools: [String] = []
        private var ids: Set<String> = []
        private var done = false
        private var errors: [String] = []
        private let stopAt: Set<String>

        init(stopAt: Set<String>) { self.stopAt = stopAt }

        func add(_ data: Data, isError: Bool) {
            guard !data.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if isError {
                errors += String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                return
            }
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...newline)
                // A call shows up twice, started and completed, under one item id.
                if !done, let call = RealSelection.toolCall(in: line), ids.insert(call.id).inserted {
                    tools.append(call.tool)
                    if stopAt.contains(call.tool) || tools.count >= RealSelection.callLimit { done = true }
                }
                if RealSelection.turnEnded(line) { done = true }
            }
        }

        var state: (tools: [String], done: Bool) { lock.lock(); defer { lock.unlock() }; return (tools, done) }
        var lastError: String? { lock.lock(); defer { lock.unlock() }; return errors.last { !$0.contains("Reading additional input") } }
    }
}

extension Selection {
    /// The real check: one Codex run per try. The pick is the wanted tool when Codex called it,
    /// else the first tool it called, else `none`.
    public static func checkCalls(tools: [String], writes: Set<String> = [], requests: [(tool: String, prompt: String)], run: RealSelection,
                                  tries: Int = 1, atOnce: Int = 1) -> [SelectionResult] {
        each(requests.count, atOnce: atOnce) { index in
            let request = requests[index]
            var result = SelectionResult(tool: request.tool, prompt: request.prompt, picks: [], error: nil)
            for _ in 0..<max(tries, 1) {
                do {
                    // A name the app does not publish would be Codex's own invention: dropped.
                    let called = try run.calls(for: request.prompt, wanted: request.tool, writes: writes).filter(tools.contains)
                    result.paths.append(called)
                    result.picks.append(called.contains(request.tool) ? request.tool : called.first ?? "none")
                } catch let error as ModelClientError {
                    result.error = error.description
                    break
                } catch {
                    result.error = error.localizedDescription
                    break
                }
            }
            return result
        }
    }
}
