import Foundation

extension MCPServer {
    /// What the `mcp` relay does when the app behind `liveSocket` is not running.
    public enum LiveFallback: Sendable, Equatable {
        /// List every tool, and fail each call with a message that says to open the app.
        case refuse
        /// Serve the reads from this process. Writes are not listed.
        case readsOnly
    }

    /// Serve the selected actions over stdio when the app binary is launched as `<binary> mcp`.
    ///
    /// Call this first in a custom entry point, before any AppKit or SwiftUI setup:
    ///
    ///     @main enum Entry {
    ///         static func main() {
    ///             MCPServer.serveIfRequested(name: "MyApp", actions: MyActions.all, reads: ["searchNotes"])
    ///             MyApp.main()
    ///         }
    ///     }
    ///
    /// Without the `mcp` argument it returns at once and the app launches normally. With it, the
    /// process never returns: it answers JSON-RPC lines on stdin, writes only protocol messages to
    /// stdout, logs to stderr and exits when stdin closes. `mcp --check` prints the exposed tool
    /// names and exits, so tooling can confirm the binding without speaking MCP.
    ///
    /// Writes need `confirmWrite`. The default denies every write.
    ///
    /// Receipts keep only SHA-256 digests of arguments and results unless `receiptContent` is
    /// `.full`, so a clipboard or document app never persists the user's data in the log. The log
    /// lives in `~/Library/Application Support/<name>/Ergon`, or in `receiptsDirectory`, or in
    /// `$ERGON_RECEIPTS_DIR` when that is set.
    ///
    /// `prepare` runs once on the main actor before the first request, for async setup such as
    /// loading the app's store. If it throws, the server exits with the error on stderr.
    ///
    /// With `liveSocket`, the process first connects to the running app, which serves the same
    /// name with `serveOverSocket`, and only relays bytes. The app then owns the tools, the
    /// approval prompt and the receipts, and `actions` is never evaluated here. If the app is not
    /// running, `whenAppIsClosed` decides what this process serves, and stderr says which.
    ///
    /// `ERGON_LOCAL=1` in the environment skips the running app and serves reads only from this
    /// process, so tooling such as `ergon verify` checks the binding without touching the user's
    /// open app. Writes are never served that way.
    ///
    /// With `registerInCatalog`, a normal launch also writes the app's entry in the per-user Ergon
    /// catalog (see ``CatalogEntry``) when it is missing or out of date, and never fails the launch.
    /// `mcp --register` writes it and exits, recording the command line it was given minus
    /// `--register`. A registered app stays unreachable through `ergon catalog mcp` until the user
    /// runs `ergon catalog allow`.
    public nonisolated static func serveIfRequested(
        name: String,
        actions: @autoclosure () -> [DynamicTool],
        reads: Set<String>,
        writes: Set<String> = [],
        arguments: [String] = CommandLine.arguments,
        receiptContent: ReceiptContent = .digests,
        receiptsDirectory: URL? = nil,
        liveSocket: String? = nil,
        whenAppIsClosed: LiveFallback = .refuse,
        prepare: @escaping @MainActor @Sendable () async throws -> Void = {},
        registerInCatalog: Bool = true,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false }
    ) {
        guard arguments.count >= 2, arguments[1] == "mcp" else {
            if registerInCatalog, Thread.isMainThread, let executable = ownExecutable() {
                // Best effort: a launch never fails because the catalog cannot be written.
                do {
                    let actions = actions()
                    let entry = try MainActor.assumeIsolated {
                        try catalogEntry(name: name, actions: actions, reads: reads, writes: writes, command: [executable, "mcp"])
                    }
                    try entry.register(in: CatalogEntry.directory())
                } catch {
                    note("Ergon catalog entry not written: \(error)")
                }
            }
            return
        }
        let options = Array(arguments.dropFirst(2))
        guard options.isEmpty || options == ["--check"] || options == ["--register"] else {
            fail("Usage: \(name) mcp [--check | --register]. Unexpected: \(options.joined(separator: " "))")
        }
        guard Thread.isMainThread else { fail("Call serveIfRequested from the main thread.") }
        if options == ["--register"] {
            guard let executable = ownExecutable() else { fail("Cannot find this app's executable path.") }
            // The real command line, so flags the app strips before this call (such as a test mode) are kept.
            let command = [executable] + CommandLine.arguments.dropFirst().filter { $0 != "--register" }
            do {
                let actions = actions()
                let entry = try MainActor.assumeIsolated {
                    _ = validate(actions, reads: reads, writes: writes)
                    return try catalogEntry(name: name, actions: actions, reads: reads, writes: writes, command: command)
                }
                let directory = try CatalogEntry.directory()
                let wrote = try entry.register(in: directory)
                print("\(wrote ? "Registered" : "Already registered") \(entry.id) in \(directory.path(percentEncoded: false))")
                for tool in entry.tools { print("\(tool.name)\t\(tool.effect)") }
                exit(0)
            } catch {
                fail("Cannot register \(name) in the Ergon catalog. \(error)")
            }
        }
        var writes = writes
        var unavailable: String?
        #if canImport(Darwin)
        if liveSocket != nil, options.isEmpty, ProcessInfo.processInfo.environment["ERGON_LOCAL"] == "1" {
            writes = []
            note("ERGON_LOCAL=1: not relaying to the running \(name) app. Serving reads only from this process.")
        } else if let liveSocket, options.isEmpty {
            do {
                let path = try LiveSocket.path(for: liveSocket)
                var reason = "\(name) is not running. Open it and try again."
                do {
                    let fd = try LiveSocket.connect(to: path)
                    note("Relaying to the running \(name) app at \(path).")
                    try LiveSocket.relay(socket: fd, input: STDIN_FILENO, output: STDOUT_FILENO)
                    exit(0)
                } catch LiveSocket.Failure.system(_, ECONNREFUSED) {
                    // The socket file exists but nothing accepts: the app quit without cleaning up,
                    // or it is open and its live server failed to start.
                    reason =
                        "No \(name) server is listening. If \(name) is open, its Ergon live server "
                        + "failed to start; quit and reopen it, and check its log for the reason."
                } catch LiveSocket.Failure.system(_, ENOENT) {
                } catch LiveSocket.Failure.system(_, ENOTDIR) {
                }
                switch whenAppIsClosed {
                case .refuse:
                    unavailable = reason
                    note(reason + " Listing its tools; every call fails until it is reachable.")
                case .readsOnly:
                    writes = []
                    note(reason + " Serving reads only from this process.")
                }
            } catch {
                fail("Cannot reach the running \(name) app. \(error)")
            }
        }
        #endif
        let actions = actions()
        let names = MainActor.assumeIsolated { validate(actions, reads: reads, writes: writes) }
        if options == ["--check"] {
            for item in names { print("\(item)\t\(writes.contains(item) ? "write" : "read")") }
            exit(0)
        }
        let receipts: URL
        do {
            // A refusing stand-in runs nothing, so it keeps no log and cannot fail on one.
            receipts =
                unavailable == nil
                ? try receiptsURL(for: name, in: receiptsDirectory)
                : URL.temporaryDirectory.appending(path: "ergon-refuse-\(getpid()).jsonl")
        } catch {
            fail("Cannot prepare the receipt log. \(error.localizedDescription)")
        }
        Task { @MainActor in
            let server: MCPServer
            do {
                try await prepare()
                server = try MCPServer(
                    name: name, actions: actions, exposing: reads, allowingWrites: writes, receiptsURL: receipts,
                    receiptContent: receiptContent, confirmWrite: confirmWrite)
                server.unavailableMessage = unavailable
            } catch {
                fail("Cannot start the MCP server for \(name). \(error)")
            }
            for await line in StandardInput.lines() {
                guard let response = await server.handle(line) else { continue }
                do {
                    try FileHandle.standardOutput.write(contentsOf: Data((response + "\n").utf8))
                } catch {
                    exit(0)
                }
            }
            exit(0)
        }
        dispatchMain()
    }

    /// One receipt log per app. A second concurrent server (another client) gets its own file,
    /// because the hash chain has a single writer.
    nonisolated static func receiptsURL(for name: String, in override: URL? = nil) throws -> URL {
        let directory: URL
        if let override {
            directory = override
        } else if let env = ProcessInfo.processInfo.environment["ERGON_RECEIPTS_DIR"], !env.isEmpty {
            directory = URL(filePath: env, directoryHint: .isDirectory)
        } else {
            let base = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            directory = base.appending(path: safe.isEmpty ? "App" : safe).appending(path: "Ergon")
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: "receipts.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 {
            // Held for the life of the process.
            return directory.appending(path: "receipts.jsonl")
        }
        if lock >= 0 { close(lock) }
        return directory.appending(path: "receipts-\(getpid()).jsonl")
    }

    /// The exposed names in order, or exit with a message that names the problem.
    private static func validate(_ actions: [DynamicTool], reads: Set<String>, writes: Set<String>) -> [String] {
        let catalog: [ActionRuntime.Action]
        do {
            catalog = try ActionRuntime.describe(actions)
        } catch {
            fail("Invalid action registration: \(error)")
        }
        let selected = reads.union(writes)
        if selected.isEmpty { fail("No actions selected. Pass at least one name in reads or writes.") }
        let both = reads.intersection(writes)
        if !both.isEmpty { fail("Listed as both read and write: \(both.sorted().joined(separator: ", "))") }
        let known = Set(catalog.map(\.name))
        let missing = selected.subtracting(known)
        if !missing.isEmpty {
            fail(
                "Not registered: \(missing.sorted().joined(separator: ", ")). "
                    + "Registered: \(catalog.map(\.name).joined(separator: ", "))")
        }
        for item in catalog where selected.contains(item.name) {
            let wantsWrite = writes.contains(item.name)
            if wantsWrite != (item.effect == .irreversible) {
                fail("\(item.name) is registered as \(item.effect) but listed as \(wantsWrite ? "a write" : "a read").")
            }
        }
        return catalog.map(\.name).filter(selected.contains)
    }

    private nonisolated static func note(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private nonisolated static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(64)
    }
}

/// Reads stdin on its own thread so the main queue stays free for MainActor work.
private enum StandardInput {
    static func lines() -> AsyncStream<String> {
        AsyncStream { continuation in
            let thread = Thread {
                while let line = readLine(strippingNewline: true) {
                    continuation.yield(line)
                }
                continuation.finish()
            }
            thread.start()
        }
    }
}
