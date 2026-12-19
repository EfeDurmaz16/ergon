import Foundation

/// Why reading the next message failed.
package enum LineError: Error, Equatable {
    case timeout
    /// Standard output closed (the process exited or closed it).
    case ended
    case malformed(String)
    case tooLarge
    case launch(String)
    case write(String)
}

/// A child process that speaks newline-delimited JSON on stdin/stdout. Standard error is
/// kept in a bounded buffer for diagnostics. Every read has a hard timeout; callers kill
/// the process when one fires.
package final class LineProcess: @unchecked Sendable {
    package static let maxLine = 4 * 1024 * 1024
    static let maxStderr = 64 * 1024

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private var pending = Data()
    private var queue: [JSON] = []
    private var failure: LineError?
    private var waiter: (token: UInt64, continuation: CheckedContinuation<JSON, Error>)?
    private var nextToken: UInt64 = 0
    private var stderrTail = Data()
    /// The first part of standard error. A crash names its reason at the top and then prints a
    /// stack trace long enough to push it out of the tail.
    private var stderrHead = Data()

    package init(executable: URL, arguments: [String], environment: [String: String], directory: URL) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    package var processIdentifier: Int32 { process.processIdentifier }

    package func start() throws(LineError) {
        // A write to a closed pipe must fail with EPIPE, not kill the verifier.
        signal(SIGPIPE, SIG_IGN)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.receive(data)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.receiveStderr(data)
            }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            throw .launch(error.localizedDescription)
        }
    }

    package func send(_ value: JSON) throws(LineError) {
        do {
            var data = try value.encoded()
            data.append(0x0A)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw .write(error.localizedDescription)
        }
    }

    /// The next message, waiting at most `timeout`.
    package func next(timeout: Duration) async throws -> JSON {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSON, Error>) in
            lock.lock()
            if !queue.isEmpty {
                let message = queue.removeFirst()
                lock.unlock()
                continuation.resume(returning: message)
                return
            }
            if let failure {
                lock.unlock()
                continuation.resume(throwing: failure)
                return
            }
            nextToken += 1
            let token = nextToken
            waiter = (token, continuation)
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds) { [weak self] in
                self?.expire(token)
            }
        }
    }

    private func expire(_ token: UInt64) {
        lock.lock()
        guard let current = waiter, current.token == token else {
            lock.unlock()
            return
        }
        waiter = nil
        lock.unlock()
        current.continuation.resume(throwing: LineError.timeout)
    }

    private func receive(_ data: Data) {
        var deliveries: [(CheckedContinuation<JSON, Error>, Result<JSON, LineError>)] = []
        lock.lock()
        func deliver(_ result: Result<JSON, LineError>) {
            if case .failure(let error) = result {
                if failure == nil { failure = error }
            }
            if let current = waiter {
                waiter = nil
                deliveries.append((current.continuation, result))
            } else if case .success(let message) = result {
                queue.append(message)
            }
        }
        if failure == nil {
            if data.isEmpty {
                output.fileHandleForReading.readabilityHandler = nil
                deliver(.failure(.ended))
            } else {
                pending.append(data)
                while failure == nil, let end = pending.firstIndex(of: 0x0A) {
                    let line = pending[pending.startIndex..<end]
                    pending = Data(pending[pending.index(after: end)...])
                    if line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { continue }
                    do {
                        let message = try JSON.parse(Data(line))
                        if case .object = message {
                            deliver(.success(message))
                        } else {
                            deliver(.failure(.malformed("a message that is not a JSON object")))
                        }
                    } catch {
                        let preview = String(decoding: line.prefix(200), as: UTF8.self)
                        deliver(.failure(.malformed("non-JSON output: \(preview)")))
                    }
                }
                if failure == nil, pending.count > Self.maxLine { deliver(.failure(.tooLarge)) }
            }
        } else if data.isEmpty {
            output.fileHandleForReading.readabilityHandler = nil
        }
        lock.unlock()
        for (continuation, result) in deliveries { continuation.resume(with: result.mapError { $0 as Error }) }
    }

    private func receiveStderr(_ data: Data) {
        lock.lock()
        if stderrHead.count < Self.maxStderr { stderrHead.append(data.prefix(Self.maxStderr - stderrHead.count)) }
        stderrTail.append(data)
        if stderrTail.count > Self.maxStderr {
            stderrTail = Data(stderrTail.suffix(Self.maxStderr))
        }
        lock.unlock()
    }

    /// The last `count` non-empty lines of standard error.
    package func stderrLines(last count: Int = 12) -> [String] {
        lock.lock()
        let text = String(decoding: stderrTail, as: UTF8.self)
        let head = String(decoding: stderrHead, as: UTF8.self)
        lock.unlock()
        func lines(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        let tail = Array(lines(text).suffix(count))
        // The reason first, when the tail no longer holds it.
        guard let reason = CrashReason.find(in: lines(head)), !tail.contains(reason) else { return tail }
        return [reason] + tail
    }

    package var isRunning: Bool { process.isRunning }

    package var exitStatus: Int32? { process.isRunning ? nil : process.terminationStatus }

    package func closeInput() {
        try? input.fileHandleForWriting.close()
    }

    package func kill() {
        if process.isRunning { Foundation.kill(process.processIdentifier, SIGKILL) }
    }

    /// Closes stdin, waits up to `grace` for a clean exit, then kills.
    package func shutdown(grace: Duration = .seconds(2)) async {
        closeInput()
        let clock = ContinuousClock()
        let deadline = clock.now + grace
        while process.isRunning, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if process.isRunning {
            kill()
            let hard = clock.now + .seconds(2)
            while process.isRunning, clock.now < hard {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        // Let the last stderr bytes drain before callers read diagnostics.
        try? await Task.sleep(for: .milliseconds(20))
    }
}

extension Duration {
    package var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    var milliseconds: Double { seconds * 1000 }
}

/// Runs a short command to completion and returns its exit status and output.
func runToCompletion(
    executable: URL, arguments: [String], environment: [String: String], directory: URL, timeout: Duration
) async throws -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = directory
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    // Drain both pipes concurrently so a chatty child cannot block on a full pipe.
    async let stdoutData = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
    async let stderrData = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
    while process.isRunning, clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
    if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        _ = await (stdoutData, stderrData)
        throw LineError.timeout
    }
    let (o, e) = await (stdoutData, stderrData)
    return (process.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
}
