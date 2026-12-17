import Foundation

extension MCPServer {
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
    public nonisolated static func serveIfRequested(
        name: String,
        actions: @autoclosure () -> [DynamicTool],
        reads: Set<String>,
        writes: Set<String> = [],
        arguments: [String] = CommandLine.arguments,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false }
    ) {
        guard arguments.count >= 2, arguments[1] == "mcp" else { return }
        let options = Array(arguments.dropFirst(2))
        guard options.isEmpty || options == ["--check"] else {
            fail("Usage: \(name) mcp [--check]")
        }
        let actions = actions()
        let receipts: URL
        do {
            receipts = try receiptsURL(for: name)
        } catch {
            fail("Cannot prepare the receipt log. \(error.localizedDescription)")
        }
        guard Thread.isMainThread else { fail("Call serveIfRequested from the main thread.") }
        if options == ["--check"] {
            MainActor.assumeIsolated { check(actions, reads: reads, writes: writes) }
        }
        Task { @MainActor in
            let server: MCPServer
            do {
                server = try MCPServer(
                    actions: actions, exposing: reads, allowingWrites: writes, receiptsURL: receipts,
                    confirmWrite: confirmWrite)
            } catch {
                fail("Invalid MCP selection. \(error)")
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
    nonisolated static func receiptsURL(for name: String) throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let directory = base.appending(path: safe.isEmpty ? "App" : safe).appending(path: "Ergon")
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

    private static func check(_ actions: [DynamicTool], reads: Set<String>, writes: Set<String>) -> Never {
        do {
            let catalog = try ActionRuntime.describe(actions)
            let names = reads.union(writes)
            let missing = names.subtracting(catalog.map(\.name))
            guard missing.isEmpty, !names.isEmpty, reads.isDisjoint(with: writes) else {
                fail("Unknown or invalid selection: \(missing.sorted().joined(separator: ", "))")
            }
            for item in catalog where names.contains(item.name) {
                print("\(item.name)\t\(writes.contains(item.name) ? "write" : "read")")
            }
            exit(0)
        } catch {
            fail("Invalid actions. \(error)")
        }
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
