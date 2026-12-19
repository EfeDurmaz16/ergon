import CryptoKit
import Dispatch
import Foundation

#if canImport(Darwin)
import Darwin

/// The socket files this process listens on, removed when it ends: on `exit`, which is how an
/// app quits, and on SIGTERM and SIGINT, which end a process without running any of its code.
/// A crash or SIGKILL still leaves the file; the next launch finds nobody answering and replaces it.
enum SocketFiles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var paths: Set<String> = []
    nonisolated(unsafe) private static var sources: [any DispatchSourceSignal] = []
    nonisolated(unsafe) private static var installed = false

    static func add(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        paths.insert(path)
        guard !installed else { return }
        installed = true
        atexit { SocketFiles.removeAll() }
        for number in [SIGTERM, SIGINT] {
            // An app that handles the signal itself, or ignores it, keeps doing so.
            var current = sigaction()
            guard sigaction(number, nil, &current) == 0, isHandler(current, SIG_DFL) else { continue }
            signal(number, SIG_IGN)
            // Not the main queue: a busy main thread must not make the app deaf to SIGTERM.
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler {
                // The app took the signal over after this was set up: it decides, not Ergon.
                var now = sigaction()
                guard sigaction(number, nil, &now) == 0, isHandler(now, SIG_IGN) else { return }
                SocketFiles.removeAll()
                // End the way the signal would have ended the process, with the same status.
                signal(number, SIG_DFL)
                raise(number)
            }
            source.resume()
            sources.append(source)
        }
    }

    private static func isHandler(_ action: sigaction, _ handler: sig_t?) -> Bool {
        unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(handler, to: Int.self)
    }

    static func remove(_ path: String) {
        lock.lock()
        paths.remove(path)
        lock.unlock()
        unlink(path)
        unlink(LiveSocket.Copy.file(for: path))
    }

    static func removeAll() {
        lock.lock()
        let all = paths
        paths = []
        lock.unlock()
        for path in all {
            unlink(path)
            unlink(LiveSocket.Copy.file(for: path))
        }
    }
}

/// The local channel between a running app and its own `<binary> mcp` relay.
///
/// The app listens on a Unix-domain socket in a private directory. The `mcp` process an AI client
/// launches connects to it and copies bytes both ways. Authority stays in the app: the tools, the
/// approval prompt and the receipt log all live there. The relay never decides anything.
///
/// Only a peer with the same user id is served, checked with `getpeereid`. A dropped connection
/// cancels any write waiting for approval, so it is denied and receipted, never run.
public enum LiveSocket {
    /// Why a live socket could not be served or reached.
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// `sun_path` holds 104 bytes including the terminator.
        case pathTooLong(String)
        /// The directory is not a private directory owned by this user.
        case unsafeDirectory(String)
        /// Another process already serves this socket.
        case alreadyServing(String)
        /// The peer runs as another user.
        case foreignPeer(uid_t)
        /// A system call failed: which one, and its `errno`.
        case system(String, Int32)

        public var description: String {
            switch self {
            case .pathTooLong(let path): "Socket path is longer than 103 bytes: \(path)"
            case .unsafeDirectory(let path): "Socket directory must be a 0700 directory owned by this user: \(path)"
            case .alreadyServing(let path): "Another process already serves \(path)"
            case .foreignPeer(let uid): "Refused a peer running as uid \(uid)"
            case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
    }

    /// The executable of this process, with links resolved. The app and its `mcp` relay are the
    /// same file, so both get the same answer without being told anything.
    public static var ownExecutable: String {
        let path = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Eight hex digits that stand for one executable file: the start of the SHA-256 of its path.
    /// It keeps two copies of an app with the same name apart, such as a debug build and the
    /// installed one. It is a label, not a secret: the folder and the peer check do the guarding.
    public static func key(forExecutable path: String) -> String {
        // Links are resolved the way Foundation does it, which the tools package does too.
        // `realpath` answers differently under /private/tmp.
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return SHA256.hash(data: Data(resolved.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// The name part of the socket file: letters, digits, `-`, `_` and `.`, at most 40.
    static func safeName(_ name: String) -> String {
        let safe = name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        return safe.isEmpty ? "app" : String(safe.prefix(40))
    }

    /// `<base>/ergon-<uid>/<name>-<key>.sock`, where `base` defaults to the process temporary
    /// directory and `key` is ``key(forExecutable:)`` of `executable`, by default this process's
    /// own. So a copy of the app answers only its own `mcp` relay.
    ///
    /// A sandboxed app and its own binary launched as `mcp` share one container, so both ends
    /// compute the same path. The directory is created with mode 0700 and checked on every call.
    /// In a container the path is often longer than the 104 bytes of `sun_path`; ``connect(to:)``
    /// and the server reach such a path from inside its directory (see ``withAddress(_:_:)``).
    public static func path(for name: String, in base: URL? = nil, executable: String? = nil) throws -> String {
        // ERGON_SOCKET_DIR moves it for a test run, so the run cannot meet an app of the same name
        // that is open on the machine. The app and its `mcp` relay must both have it.
        let override = ProcessInfo.processInfo.environment["ERGON_SOCKET_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let root = base ?? URL(filePath: override ?? NSTemporaryDirectory(), directoryHint: .isDirectory)
        let directory = root.appending(path: "ergon-\(getuid())", directoryHint: .isDirectory).path
        let path = directory + "/" + safeName(name) + "-" + key(forExecutable: executable ?? ownExecutable) + ".sock"
        if mkdir(directory, 0o700) != 0, errno != EEXIST { throw Failure.system("mkdir", errno) }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
            info.st_mode & 0o077 == 0
        else { throw Failure.unsafeDirectory(directory) }
        return path
    }

    /// Which executable serves a socket: a small file beside it, written by the app that listens.
    ///
    /// The file is `<name>-<key>.copy`, mode 0600, and holds JSON with exactly these two members:
    /// `{"executable":"/Applications/Desk.app/Contents/MacOS/Desk","size":183920}`. Other tools
    /// read it (the catalog does), so the names and meanings stay as they are.
    ///
    /// The socket's name holds only a hash, and a relay that finds another copy of its app
    /// running has to be able to say where that copy is.
    public struct Copy: Codable, Equatable, Sendable {
        /// The resolved path of the app's executable.
        public var executable: String
        /// Its size in bytes, which a relay compares with its own when Gatekeeper moved the app.
        public var size: Int64

        /// The file that describes the copy listening at `socket`.
        static func file(for socket: String) -> String { String(socket.dropLast(".sock".count)) + ".copy" }

        static func of(executable: String) -> Copy {
            var info = stat()
            return Copy(executable: executable, size: stat(executable, &info) == 0 ? Int64(info.st_size) : -1)
        }

        /// True when `other` is this same app as Gatekeeper runs it from a download: under a
        /// random read-only path that ends the way this one does, with the same executable.
        func isTranslocated(_ other: Copy) -> Bool {
            guard other.executable.contains("/AppTranslocation/"), size >= 0, size == other.size else { return false }
            let mine = executable.split(separator: "/").suffix(4)
            return mine.count == 4 && mine.elementsEqual(other.executable.split(separator: "/").suffix(4))
        }
    }

    /// Another copy of the app `name` that is listening now, when the one at `path` is not:
    /// its socket and what it says about itself. A socket nobody answers is not a copy.
    public static func otherCopy(of name: String, besides path: String) -> (socket: String, copy: Copy?)? {
        let directory = (path as NSString).deletingLastPathComponent
        let prefix = safeName(name) + "-"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return nil }
        for file in files.sorted() where file.hasPrefix(prefix) && file.hasSuffix(".sock") {
            // Exactly the eight digits of a key between the name and the suffix: `Desk-` must
            // not match `Desk-Pro-1a2b3c4d.sock`.
            let key = file.dropFirst(prefix.count).dropLast(".sock".count)
            let socket = directory + "/" + file
            guard key.count == 8, key.allSatisfy(\.isHexDigit), socket != path, let fd = try? connect(to: socket) else { continue }
            close(fd)
            let copy = FileManager.default.contents(atPath: Copy.file(for: socket)).flatMap { try? JSONDecoder().decode(Copy.self, from: $0) }
            return (socket, copy)
        }
        return nil
    }

    /// Runs `body` on the main actor each time `source` fires.
    ///
    /// The source is on the main queue, but that is the main thread only while the app runs a
    /// run loop. A helper that parks its main thread with `dispatchMain()` has its main queue
    /// served by another thread, and assuming the main actor there ends the process. So the
    /// handler hops instead. The source waits meanwhile: the descriptor stays readable until
    /// `body` has read it, and a source left running would fire again and again.
    static func onMainActor(_ source: any DispatchSourceRead, _ body: @escaping @MainActor () -> Void) {
        nonisolated(unsafe) let source = source
        source.setEventHandler {
            source.suspend()
            Task { @MainActor in
                body()
                // Also after a cancel: a suspended source never runs its cancel handler.
                source.resume()
            }
        }
    }

    /// Connect to a listening app. Throws if nothing listens there.
    public static func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system("socket", errno) }
        let code: Int32
        do {
            code = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        } catch {
            close(fd)
            throw error
        }
        guard code == 0 else {
            close(fd)
            throw Failure.system("connect", code)
        }
        guard noSigPipe(fd) else {
            let code = errno
            close(fd)
            throw Failure.system("setsockopt", code)
        }
        return fd
    }

    /// The effective user id of the process on the other end.
    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid = uid_t()
        var gid = gid_t()
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Copy `input` to `socket` and `socket` to `output` until the app closes the connection or
    /// `output` fails. Closing `input` half-closes the socket, which the app treats as a dropped
    /// peer. Refuses a socket owned by another user. Blocks the calling thread.
    public static func relay(socket fd: Int32, input: Int32, output: Int32) throws {
        defer { close(fd) }
        guard let uid = peerUID(fd) else { throw Failure.system("getpeereid", errno) }
        guard uid == getuid() else { throw Failure.foreignPeer(uid) }
        let upstream = Thread {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(input, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0, writeAll(fd, buffer, count) else { break }
            }
            shutdown(fd, SHUT_WR)
        }
        upstream.start()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0, writeAll(output, buffer, count) else { return }
        }
    }

    /// Answer a client the app cannot serve now, then close it. The error carries the id of the
    /// client's first request, so the client shows it as the answer to that request. Notifications
    /// before it are skipped. Waits at most two seconds and reads at most 64 KiB; after that the
    /// error goes out with a null id.
    static func refuseBusy(_ fd: Int32, message: String) {
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var id = JSONValue.null
        var pending: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        search: while pending.count < 65_536 {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            pending.append(contentsOf: chunk[0..<count])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                guard case .object(let request)? = JSONValue(jsonString: line) else { break search }
                switch request["id"] {
                case nil: continue
                case .string(let value)?: id = .string(value)
                case .number(let n)? where abs(n) <= 9_007_199_254_740_991 && n.rounded() == n: id = .number(n)
                default: break
                }
                break search
            }
        }
        let error: JSONValue = .object([
            "jsonrpc": .string("2.0"), "id": id,
            "error": .object(["code": .number(-32001), "message": .string(message)]),
        ])
        let bytes = Array((error.jsonString + "\n").utf8)
        writeAll(fd, bytes, bytes.count)
    }

    // MARK: Internals

    static let socketPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < socketPathCapacity else { throw Failure.pathTooLong(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    private static let directoryLock = NSLock()

    /// Calls `body` with the address of `path` and returns 0 when it returned 0, else its errno.
    ///
    /// A path that fits `sun_path` is passed whole. A longer one is passed as its file name, with
    /// the process working directory moved to the socket's directory for that one call and moved
    /// back right after, under a lock. Darwin has no public `bindat` or `connectat`, so this is the
    /// way to reach a socket deep in an app container. Only the long case changes directory.
    static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        func call(_ address: inout sockaddr_un) -> Int32 {
            let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) } }
            return result == 0 ? 0 : errno
        }
        if path.utf8.count < socketPathCapacity {
            var whole = try address(path)
            return call(&whole)
        }
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { throw Failure.pathTooLong(path) }
        let directory = String(path[..<slash])
        var name = try address(String(path[path.index(after: slash)...]))
        directoryLock.lock()
        defer { directoryLock.unlock() }
        guard let saved = getcwd(nil, 0) else { throw Failure.system("getcwd", errno) }
        defer { free(saved) }
        guard chdir(directory) == 0 else { throw Failure.system("chdir", errno) }
        let code = call(&name)
        guard chdir(saved) == 0 else { throw Failure.system("chdir", errno) }
        return code
    }

    /// Without this option a write to a peer that has gone raises SIGPIPE, which ends the whole
    /// process. macOS refuses the option on a socket its peer already reset, so the result
    /// matters: a socket that did not take it must not be written to.
    static func noSigPipe(_ fd: Int32) -> Bool {
        var on: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    @discardableResult
    static func writeAll(_ fd: Int32, _ bytes: [UInt8], _ count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, count - offset) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}

/// The app side of ``LiveSocket``. Serves several clients on the main actor, each with its own
/// handshake. Reads from different clients interleave. Writes share one lock in ``MCPServer``:
/// while one waits for the user, a write from any client is refused with `write_pending`.
///
/// Reads come off a dispatch source on the main queue and never block, and writes go out on a
/// private serial queue, so the UI keeps running while a client waits for an answer.
@MainActor
public final class LiveSocketServer {
    /// The path of the socket file.
    public let path: String
    /// True after the server was stopped. A stopped server does not start again.
    private(set) var isStopped = false

    package let server: MCPServer
    private let listener: Int32
    private let source: DispatchSourceRead
    private let acceptPeer: @Sendable (uid_t) -> Bool
    private var connections: [ObjectIdentifier: LiveConnection] = [:]
    /// Clients served at once. One more is told why it was refused, then closed.
    var maximumClients = 8

    init(server: MCPServer, path: String, acceptPeer: @escaping @Sendable (uid_t) -> Bool) throws {
        self.server = server
        self.path = path
        self.acceptPeer = acceptPeer
        // A live listener means another copy of the app is running. Never steal its socket.
        if let fd = try? LiveSocket.connect(to: path) {
            close(fd)
            throw LiveSocket.Failure.alreadyServing(path)
        }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LiveSocket.Failure.system("socket", errno) }
        let bound: Int32
        do {
            bound = try LiveSocket.withAddress(path) { bind(fd, $0, $1) }
        } catch {
            close(fd)
            throw error
        }
        // The queue is longer than the client limit: connections wait here while the main thread
        // is busy, and one that finds it full is refused as if the app were closed.
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0,
            fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0
        else {
            let code = bound != 0 ? bound : errno
            close(fd)
            unlink(path)
            throw LiveSocket.Failure.system(bound != 0 ? "bind" : "listen", code)
        }
        listener = fd
        SocketFiles.add(path)
        // Which copy of the app this is, for a relay of another copy that finds it running.
        if let data = try? JSONEncoder().encode(LiveSocket.Copy.of(executable: LiveSocket.ownExecutable)) {
            FileManager.default.createFile(atPath: LiveSocket.Copy.file(for: path), contents: data, attributes: [.posixPermissions: 0o600])
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        LiveSocket.onMainActor(source) { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    /// Stop listening, drop every client and remove the socket file.
    /// A write waiting for approval is cancelled, so it is denied.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        source.cancel()
        SocketFiles.remove(path)
        for connection in Array(connections.values) { connection.drop() }
    }

    deinit {
        source.cancel()
        SocketFiles.remove(path)
    }

    /// True while at least one client is connected.
    var hasClient: Bool { !connections.isEmpty }
    /// How many clients are connected now.
    var clientCount: Int { connections.count }

    /// Serial queues get threads of their own, apart from the shared pool.
    private let refusals = (0..<4).map { DispatchQueue(label: "dev.ergon.live-socket.refuse-\($0)") }
    private var nextRefusal = 0
    /// Clients being told they are past the limit. More than this at once are closed unanswered,
    /// so a crowd of silent connections cannot hold descriptors while they wait their turn.
    private var refusing = 0
    private static let maximumRefusals = 64

    private func acceptPending() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            // The accepted socket must block: reads only run when the source says data is ready.
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            // A peer that reset the connection before this point leaves a socket that cannot be
            // protected from SIGPIPE. It is gone, so there is nobody to answer.
            guard LiveSocket.noSigPipe(fd), let uid = LiveSocket.peerUID(fd), acceptPeer(uid) else {
                close(fd)
                continue
            }
            guard connections.count < maximumClients, !isStopped else {
                let name = server.name
                let message = isStopped
                    ? "\(name) is shutting down. Try again once it is open."
                    : "\(name) is already serving \(connections.count) AI \(connections.count == 1 ? "client" : "clients"), "
                        + "which is its limit. Quit one of them or remove \(name) from it, then try again."
                // Each refusal waits up to two seconds for the client's first request, to answer
                // with its id. That wait runs on queues of this server's own: the process's shared
                // queue can be full of the app's work, and on a machine with few cores it often is.
                guard refusing < Self.maximumRefusals else {
                    close(fd)
                    continue
                }
                refusing += 1
                refusals[nextRefusal % refusals.count].async { [weak self] in
                    LiveSocket.refuseBusy(fd, message: message)
                    Task { @MainActor in self?.refusing -= 1 }
                }
                nextRefusal += 1
                continue
            }
            let connection = LiveConnection(fd: fd, server: server)
            let key = ObjectIdentifier(connection)
            connection.ended = { [weak self] in self?.connections[key] = nil }
            connections[key] = connection
        }
    }
}

/// One client. Lines in, responses out, and cancellation when the peer goes away.
@MainActor
private final class LiveConnection {
    private let fd: Int32
    private let source: DispatchSourceRead
    private let output = DispatchQueue(label: "dev.ergon.live-socket.output")
    private let continuation: AsyncStream<String>.Continuation
    private var buffer: [UInt8] = []
    /// Bytes at the front of `buffer` already known to hold no newline.
    private var scanned = 0
    /// Lines read from the client and not yet taken up by the task below.
    private var waiting = 0
    /// Reading stops above the first number and starts again at the second, so a client that
    /// sends faster than it reads its answers is held back by its own full socket.
    private static let pauseAt = 256, resumeAt = 32
    private var inputDone = false
    private var task: Task<Void, Never>?
    private var closed = false
    private var suspended = false
    private let server: MCPServer
    /// This client's own handshake and input state. Another client's never touches it.
    private let session = MCPServer.Session()
    /// Called once, after the last response is queued.
    var ended: @MainActor () -> Void = {}
    /// Larger lines are a broken or hostile peer, not a request.
    private let maximumLine = 8 << 20

    init(fd: Int32, server: MCPServer) {
        self.fd = fd
        self.server = server
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        self.continuation = continuation
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        let output = output
        // Close only after queued responses are written, so a reused descriptor is never written to.
        source.setCancelHandler { output.async { close(fd) } }
        LiveSocket.onMainActor(source) { [weak self] in self?.readable() }
        source.resume()
        let session = session
        task = Task { @MainActor [weak self] in
            for await line in lines {
                self?.took()
                guard let response = await server.handle(line, session: session) else { continue }
                // Wait until the answer has left. A client that does not read is not answered
                // faster than it reads, and nothing piles up here for it.
                await self?.send(response)
            }
            self?.finish()
            self?.ended()
        }
    }

    /// End the session. A pending approval sees a cancelled task and denies.
    func drop() {
        guard !closed else { return }
        closed = true
        continuation.finish()
        task?.cancel()
        shutdown(fd, SHUT_RDWR)
        // Stop reading now. An EOF stays readable and would spin the main queue.
        finish()
    }

    /// The peer half-closed: it sent everything it will send. Answer what is queued, but a
    /// write waiting for approval is denied, and no new write starts.
    private func inputEnded() {
        session.inputClosed = true
        inputDone = true
        if session.writing { return drop() }
        continuation.finish()
        // An EOF stays readable; suspend so it does not spin the main queue.
        pause()
    }

    private func pause() {
        guard !suspended else { return }
        source.suspend()
        suspended = true
    }

    /// The task took one line. Start reading again once it has caught up.
    private func took() {
        waiting -= 1
        guard suspended, !inputDone, !closed, waiting <= Self.resumeAt else { return }
        suspended = false
        source.resume()
    }

    private func finish() {
        if suspended {
            suspended = false
            source.resume()
        }
        source.cancel()
    }

    private func readable() {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let count = read(fd, &chunk, chunk.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        if count == 0, !closed { return inputEnded() }
        guard count > 0, !closed else { return drop() }
        buffer.append(contentsOf: chunk[0..<count])
        // Look for newlines only in what is new, and cut the buffer once. Scanning or shifting all
        // of it for every chunk makes one long line cost its length squared, on the main thread.
        var start = 0
        while let newline = buffer[max(start, scanned)...].firstIndex(of: 0x0A) {
            var end = newline
            if end > start, buffer[end - 1] == 0x0D { end -= 1 }
            continuation.yield(String(decoding: buffer[start..<end], as: UTF8.self))
            waiting += 1
            start = newline + 1
            scanned = start
        }
        if start > 0 { buffer.removeSubrange(..<start) }
        scanned = buffer.count
        if buffer.count > maximumLine { return drop() }
        if waiting >= Self.pauseAt { pause() }
    }

    /// Returns once the response is written or the write has failed. The write blocks on the
    /// output queue, never on the main actor; dropping the connection shuts the socket down,
    /// which ends a write that is stuck on a client that does not read.
    private func send(_ response: String) async {
        guard !closed else { return }
        let bytes = Array((response + "\n").utf8)
        let fd = fd
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            output.async {
                LiveSocket.writeAll(fd, bytes, bytes.count)
                done.resume()
            }
        }
    }
}

extension MCPServer {
    /// Serve this server to the app's own `mcp` relay over a Unix-domain socket.
    ///
    /// Call it on the main actor once the app has launched, and keep the returned value. Pair it
    /// with `serveIfRequested(..., liveSocket:)` using the same `socketName`. The default path is
    /// `<TMPDIR>/ergon-<uid>/<socketName>.sock`; pass `directory` to choose another base.
    public func serveOverSocket(named socketName: String, in directory: URL? = nil) throws -> LiveSocketServer {
        try serveOverSocket(named: socketName, in: directory) { $0 == getuid() }
    }

    func serveOverSocket(
        named socketName: String, in directory: URL?, acceptPeer: @escaping @Sendable (uid_t) -> Bool
    ) throws -> LiveSocketServer {
        try LiveSocketServer(
            server: self, path: LiveSocket.path(for: socketName, in: directory), acceptPeer: acceptPeer)
    }

    /// Build a server with the same rules as `serveIfRequested` and serve it on the socket.
    /// The receipt log is the app's own, so receipts from the live socket and from a fallback
    /// `mcp` process land in the same directory.
    public static func serveOverSocket(
        name: String,
        socketName: String? = nil,
        actions: [DynamicTool],
        reads: Set<String>,
        writes: Set<String> = [],
        receiptContent: ReceiptContent = .digests,
        receiptsDirectory: URL? = nil,
        about: String? = nil,
        limits: CallLimits = .standard,
        confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false }
    ) throws -> LiveSocketServer {
        let server = try MCPServer(
            name: name, actions: actions, exposing: reads, allowingWrites: writes,
            receiptsURL: receiptsURL(for: name, in: receiptsDirectory), receiptContent: receiptContent,
            confirmWrite: confirmWrite)
        server.about = about
        server.limits = limits
        return try server.serveOverSocket(named: socketName ?? name)
    }
}
#endif
