import ErgonCore
import Foundation

extension MCPServer {
    /// What the `mcp` relay does when the app behind `liveSocket` is not running.
    public enum LiveFallback: Sendable, Equatable {
        /// List every tool, and fail each call with a message that says to open the app.
        case refuse
        /// Serve the reads from this process. Writes stay listed, and each call fails with a
        /// message that says to open the app, without running anything.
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
    /// names and exits, so tooling can confirm the binding without speaking MCP. A hook a tool asks
    /// for with ``DynamicTool/hook(_:_:found:)`` but the app never wrote is a `warning:` line on
    /// stderr; a missing check also makes `--check` exit with 65.
    ///
    /// Writes need `confirmWrite`. The default denies every write.
    ///
    /// Receipts keep only keyed digests (HMAC-SHA256) of arguments and results unless
    /// `receiptContent` is `.full`, so a clipboard or document app does not persist the user's
    /// text in the log. The key is a 0600 file next to the log; whoever reads both can test a
    /// guess of a short value, so the folder stays private to the user. The log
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
    /// `about` is a sentence or two on what the app is. It turns on the `ergon://<app>/about`
    /// resource (see ``MCPServer/about``). Pass the same text to `serveOverSocket`.
    ///
    /// `ERGON_LOCAL=1` in the environment skips the running app and serves reads only from this
    /// process, so tooling such as `ergon verify` checks the binding without touching the user's
    /// open app. Writes are never run that way: they stay listed and every call fails.
    ///
    /// With `registerInCatalog`, a normal launch also writes the app's entry in the per-user Ergon
    /// catalog (see ``CatalogEntry``) when it is missing or out of date, and never fails the launch.
    /// `ERGON_CATALOG_REGISTER=0` in the environment skips that write, for test runs, self-tests and
    /// CI steps that launch the app; `mcp --register` still writes, to `$ERGON_CATALOG_DIR`.
    /// `mcp --register` writes it and exits, recording the command line it was given minus
    /// `--register`. With `ERGON_CATALOG_PRINT=1` it prints the entry's JSON instead of writing it.
    /// A registered app stays unreachable through `ergon catalog mcp` until the user runs
    /// `ergon catalog allow`.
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
        about: String? = nil,
        limits: CallLimits = .standard,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false }
    ) {
        guard arguments.count >= 2, arguments[1] == "mcp" else {
            if registerInCatalog, ProcessInfo.processInfo.environment["ERGON_CATALOG_REGISTER"] != "0",
                Thread.isMainThread, let executable = ownExecutable()
            {
                // Best effort: a launch never fails because the catalog cannot be written.
                do {
                    let actions = actions()
                    let entry = try MainActor.assumeIsolated {
                        try catalogEntry(name: name, actions: actions, reads: reads, writes: writes, command: [executable, "mcp"], liveSocket: liveSocket)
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
        // From here on standard output belongs to the protocol. Anything the app prints, here or
        // in a tool body, goes to standard error instead of into the stream a client parses.
        let out = claimStandardOutput()
        if options == ["--register"] {
            guard let executable = ownExecutable() else { fail("Cannot find this app's executable path.") }
            // The real command line, so flags the app strips before this call (such as a test mode) are kept.
            let command = [executable] + CommandLine.arguments.dropFirst().filter { $0 != "--register" }
            do {
                let actions = actions()
                let entry = try MainActor.assumeIsolated {
                    _ = validate(actions, reads: reads, writes: writes)
                    return try catalogEntry(name: name, actions: actions, reads: reads, writes: writes, command: command, liveSocket: liveSocket)
                }
                // `ergon catalog register` writes the entry itself: a sandboxed app cannot write
                // outside its container, where the shared catalog is.
                if ProcessInfo.processInfo.environment["ERGON_CATALOG_PRINT"] == "1" {
                    try out.write(contentsOf: entry.encoded())
                    exit(0)
                }
                let directory = try CatalogEntry.directory()
                let wrote = try entry.register(in: directory)
                var listing = "\(wrote ? "Registered" : "Already registered") \(entry.id) in \(directory.path(percentEncoded: false))\n"
                for tool in entry.tools { listing += "\(tool.name)\t\(tool.effect)\n" }
                try out.write(contentsOf: Data(listing.utf8))
                exit(0)
            } catch {
                fail("Cannot register \(name) in the Ergon catalog. \(error)")
            }
        }
        var unavailable: String?
        var writesUnavailable: String?
        var appClosed: String?
        if liveSocket == nil {
            // An entry with no live server: this process is all there is, and it is never the
            // running app. A tool that needs the app is refused here too, not run on a copy.
            appClosed =
                "`\(name) mcp` cannot reach the running \(name) app, and this tool needs it: this build has no Ergon live server. "
                + "Run `ergon generate` in the project and build again, or pass liveSocket: to serveIfRequested."
        }
        #if canImport(Darwin)
        if liveSocket != nil, options.isEmpty, ProcessInfo.processInfo.environment["ERGON_LOCAL"] == "1" {
            writesUnavailable =
                "ERGON_LOCAL=1 serves reads only. Open \(name) and call it without ERGON_LOCAL to approve this write."
            appClosed = "ERGON_LOCAL=1 does not reach the running \(name) app, and this tool needs it. Call it without ERGON_LOCAL."
            note("ERGON_LOCAL=1: not relaying to the running \(name) app. Serving reads only from this process.")
        } else if let liveSocket, options.isEmpty {
            do {
                let path = try LiveSocket.path(for: liveSocket)
                var reason = "\(name) is not running. Open it and try again."
                var closedBecause: String?
                do {
                    let fd: Int32
                    do {
                        fd = try LiveSocket.connect(to: path)
                        note("Relaying to the running \(name) app at \(path).")
                    } catch let missing {
                        // No app for this executable. Another copy of the app may be open.
                        let own = LiveSocket.Copy.of(executable: LiveSocket.ownExecutable)
                        guard let other = LiveSocket.otherCopy(of: liveSocket, besides: path) else { throw missing }
                        guard let copy = other.copy, own.isTranslocated(copy) else {
                            let place = other.copy.map { " at \($0.executable)" } ?? ""
                            closedBecause =
                                "A different copy of \(name) is running\(place). This entry belongs to \(own.executable), which is not open. "
                                + "Open that one, or point the client at the copy that is running."
                            throw missing
                        }
                        // Gatekeeper runs an app opened from a download out of a random folder.
                        fd = try LiveSocket.connect(to: other.socket)
                        note("Relaying to the running \(name) app, which macOS runs from \(copy.executable). Move \(name) to Applications to stop that.")
                    }
                    try LiveSocket.relay(socket: fd, input: STDIN_FILENO, output: out.fileDescriptor)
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
                if let closedBecause { reason = closedBecause }
                switch whenAppIsClosed {
                case .refuse:
                    unavailable = reason
                    note(reason + " Looked for its live server at \(path). Listing its tools; every call fails until it is reachable.")
                case .readsOnly:
                    writesUnavailable = closedBecause ?? "\(name) is not running. Open \(name) to approve this write."
                    appClosed = closedBecause ?? "\(name) is not running, and this tool reads what the running app holds. Open \(name) and try again."
                    note(reason + " Looked for its live server at \(path). Serving reads only from this process. Writes fail until it is open.")
                }
            } catch {
                fail("Cannot reach the running \(name) app. \(error)")
            }
        }
        #endif
        let actions = actions()
        let names = MainActor.assumeIsolated { validate(actions, reads: reads, writes: writes) }
        let missing = missingHooks(actions, exposed: Set(names))
        for line in missing { note("warning: " + line.message) }
        if options == ["--check"] {
            let listing = names.map { "\($0)\t\(writes.contains($0) ? "write" : "read")\n" }.joined()
            try? out.write(contentsOf: Data(listing.utf8))
            // A missing check means a bound the app asked for is not enforced, so the binding fails.
            exit(missing.contains { $0.kind != .preview } ? 65 : 0)
        }
        var receipts: URL?
        if unavailable == nil {
            do {
                receipts = try receiptsURL(for: name, in: receiptsDirectory)
            } catch {
                fail("Cannot prepare the receipt log. \(error.localizedDescription)")
            }
        }
        Task { @MainActor in
            let server: MCPServer
            do {
                if let unavailable {
                    server = try refusingStandIn(
                        name: name, actions: actions, reads: reads, writes: writes, message: unavailable)
                } else {
                    try await prepare()
                    server = try MCPServer(
                        name: name, actions: actions, exposing: reads, allowingWrites: writes, receiptsURL: receipts!,
                        receiptContent: receiptContent, confirmWrite: confirmWrite)
                }
                server.writesUnavailableMessage = writesUnavailable
                server.appClosedMessage = appClosed
                server.about = about
                server.limits = limits
            } catch {
                fail("Cannot start the MCP server for \(name). \(error)")
            }
            for await item in StandardInput.lines() {
                let answer: String?
                switch item {
                case .line(let line): answer = await server.handle(line)
                case .tooLong: answer = BoundedLineReader.refusal
                }
                guard let response = answer else { continue }
                do {
                    try out.write(contentsOf: Data((response + "\n").utf8))
                } catch {
                    exit(0)
                }
            }
            exit(0)
        }
        // Not `dispatchMain()`: that ends the main thread and hands the main queue to another
        // one, so a main actor tool body that makes a window crashes in AppKit.
        while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
    }

    /// A private copy of standard output for the protocol, with file descriptor 1 pointed at
    /// standard error. What `print` had buffered before this call follows it there.
    private nonisolated static func claimStandardOutput() -> FileHandle {
        let copy = dup(STDOUT_FILENO)
        guard copy >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
            if copy >= 0 { close(copy) }
            return FileHandle.standardOutput
        }
        _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
        setvbuf(stdout, nil, _IOLBF, 0)
        return FileHandle(fileDescriptor: copy, closeOnDealloc: false)
    }

    /// Hooks the exposed tools ask for that the app never wrote, in tool order.
    nonisolated static func missingHooks(_ actions: [DynamicTool], exposed: Set<String>) -> [(kind: AppHook.Kind, message: String)] {
        actions.filter { exposed.contains($0.name) }.flatMap { tool in
            tool.hooks.filter { !$0.found }.map { hook in
                let effect = switch hook.kind {
                case .check: "Its check does not run, so \(tool.name) is served without it."
                case .preview: "The approval prompt shows the plain preview."
                case .receiver: "Every call fails until it does, because nothing finds the object to act on."
                }
                return (hook.kind, "\(tool.name) asks for \(hook.name), but ErgonActions does not conform to it. \(effect)")
            }
        }
    }

    package nonisolated static var refusingStandInFolder: URL {
        URL.temporaryDirectory.appending(path: "ergon-refuse-\(getpid())", directoryHint: .isDirectory)
    }

    /// The server the `mcp` relay runs while the app is closed and `whenAppIsClosed` is `.refuse`.
    /// It lists the tools and fails every call with `message` before anything runs, so it keeps
    /// no receipt log: the file it must open is removed at once and never written.
    package static func refusingStandIn(
        name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String>, message: String
    ) throws -> MCPServer {
        // A folder of its own, so that what it leaves can be checked without listing the whole
        // temporary folder, which can hold hundreds of thousands of entries.
        let folder = refusingStandInFolder
        let log = folder.appending(path: "\(UUID().uuidString).jsonl")
        defer {
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: log.appendingPathExtension("head"))
            // Removes the folder only when it is empty.
            rmdir(folder.path)
        }
        let server = try MCPServer(
            name: name, actions: actions, exposing: reads, allowingWrites: writes, receiptsURL: log,
            receiptContent: .digests, confirmWrite: { _ in false })
        server.unavailableMessage = message
        return server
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
            // Inside a test process, never the developer's own folder.
            let base =
                TestFolders.isTestRun
                ? TestFolders.root
                : try FileManager.default.url(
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
    static func lines() -> AsyncStream<BoundedLineReader.Item> {
        AsyncStream { continuation in
            let thread = Thread {
                var reader = BoundedLineReader(fd: STDIN_FILENO)
                while let item = reader.next() { continuation.yield(item) }
                continuation.finish()
            }
            thread.start()
        }
    }
}

/// Lines from a file descriptor, none longer than `maximum` bytes. A longer one is dropped as
/// it arrives, so it never sits in memory, and is reported once as ``Item/tooLong``; reading
/// goes on with the line after it. The app's socket has the same limit and drops the peer.
package struct BoundedLineReader {
    package enum Item: Equatable, Sendable {
        case line(String)
        case tooLong
    }

    /// The same 8 MiB as a line on the live socket.
    package static let maximumLine = 8 << 20
    /// What a client is told about a line over the limit. It has no id to answer: the line was not read.
    package static let refusal =
        #"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Request too large: one line may be at most 8 MiB. It was not read."}}"#

    private let fd: Int32
    private let maximum: Int
    private var buffer: [UInt8] = []
    private var scanned = 0
    private var discarding = false
    private var ended = false
    /// The most bytes held at once, for tests.
    package private(set) var peak = 0

    package init(fd: Int32, maximum: Int = BoundedLineReader.maximumLine) {
        self.fd = fd
        self.maximum = maximum
    }

    /// The next line or refusal, or nil when the input has ended.
    package mutating func next() -> Item? {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let newline = buffer[scanned...].firstIndex(of: 0x0A) {
                var end = newline
                if end > 0, buffer[end - 1] == 0x0D { end -= 1 }
                // A long line can arrive whole in one read, newline included.
                let tooLong = !discarding && newline > maximum
                let line = discarding || tooLong ? nil : String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...newline)
                scanned = 0
                discarding = false
                if tooLong { return .tooLong }
                if let line { return .line(line) }
                continue
            }
            scanned = buffer.count
            if discarding {
                buffer.removeAll(keepingCapacity: true)
                scanned = 0
            } else if buffer.count > maximum {
                buffer.removeAll(keepingCapacity: false)
                scanned = 0
                discarding = true
                return .tooLong
            }
            if ended { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                ended = true
                // Like `readLine`: text after the last newline is a line too.
                guard !discarding, !buffer.isEmpty else { return nil }
                let line = String(decoding: buffer, as: UTF8.self)
                buffer.removeAll()
                scanned = 0
                return .line(line)
            }
            buffer.append(contentsOf: chunk[0..<count])
            peak = max(peak, buffer.count)
        }
    }
}
