import Foundation

extension DynamicTool {
    /// The same write, pinned to the app context it is staged in.
    ///
    /// `current` reads the context on the main thread: the front document, its content version
    /// and the selection. It is read once when the write is staged, before the user is asked, and
    /// again after approval. If the two tokens differ the write does not run and the client gets
    /// `context_changed`. So what the user approved in the preview is what runs, or nothing does.
    ///
    /// `current` may throw ``InputRejected`` when there is nothing to act on, such as no open
    /// document. At staging that text is the tool error and the user is never asked. Returning
    /// nil at staging is refused the same way.
    ///
    /// Inside the handler, call ``ErgonPinnedContext/verify()`` on the main actor right before the
    /// change. With a synchronous change this closes the last gap: no edit can land between that
    /// check and the write. Generated bindings do this.
    ///
    /// A read is returned unchanged: it has no approval to outlive.
    public func pinned(to current: @escaping @MainActor @Sendable () throws -> ErgonContextToken?) -> DynamicTool {
        pinned(to: current, aRunEndsTheContext: true)
    }

    /// The same write, pinned to the object it is staged for and to nothing else.
    ///
    /// With two documents open, the one in front when the user is asked can differ from the one
    /// in front when they approve. `receiver` finds the object on the main thread, at staging and
    /// again after approval. If it is another object, or none, the write does not run and the
    /// client gets `context_changed`. Edits and selection changes in the same object are fine:
    /// use ``pinned(to:)`` when they matter.
    ///
    /// The duplicate check is per object: the same call on another document is a new write, and
    /// the same call on the same document within the window is still a duplicate.
    ///
    /// Generated bindings add this to every write bound with `--receiver` and no `--context`.
    public func pinnedToReceiver(_ receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool {
        pinned(to: { ErgonContextToken.receiver(try receiver()) }, aRunEndsTheContext: false)
    }

    private func pinned(to current: @escaping @MainActor @Sendable () throws -> ErgonContextToken?, aRunEndsTheContext: Bool) -> DynamicTool {
        guard effect != .read else { return self }
        let name = self.name
        let prepare = self.prepare
        let previous = self.check
        let pins = PinBoard()
        // A full pin can also be held to what the client read earlier. See `liveContext`.
        let takesReference = aRunEndsTheContext && !arguments.contains { $0.name == ErgonLiveContext.argument }
        let reference = SchemaProperty(
            name: ErgonLiveContext.argument,
            description: "Optional. The `context` value a read of the same selection returned. If the document, its content or the selection is no longer that one, nothing is written and the error code is context_changed.",
            schema: .string(oneOf: []), isOptional: true)
        return DynamicTool(
            copying: self, arguments: takesReference ? arguments + [reference] : arguments,
            prepare: { arguments in
                var own = arguments.fields
                let expected = takesReference ? own.removeValue(forKey: ErgonLiveContext.argument)?.stringValue : nil
                let call = try prepare(takesReference ? ToolArguments(own) : arguments)
                guard let token = try onMain(current) else {
                    throw InputRejected("\(name) needs a current document or selection, and there is none.")
                }
                // Refused before anyone is asked: the client is about to describe something else.
                if let expected, expected != token.digest { throw ErgonContextChanged(.read) }
                pins.set(token, for: arguments)
                let pin = ErgonPinnedContext.Pin(token: token, current: current)
                var pinnedCall = Call(
                    preview: call.preview,
                    execute: {
                        defer { pins.clear(arguments) }
                        let output = try await ErgonPinnedContext.$pin.withValue(pin) {
                            try await MainActor.run { try pin.verify() }
                            return try await call.execute()
                        }
                        pins.ran()
                        return output
                    })
                // The same arguments in another context are another write, not a duplicate. Neither
                // is the same call after a run: a write changes what it was pinned to, so the app
                // can only be back in the same state because the user undid it and asked again.
                // A receiver pin holds across a run: the object is the same one afterwards.
                pinnedCall.idempotencyScope = aRunEndsTheContext ? "\(token.digest):\(pinLaunch):\(pins.runs)" : "\(token.digest):\(pinLaunch)"
                return pinnedCall
            },
            check: { inputs in
                try await previous?(inputs)
                // Staging pins before this runs, so the first pass always matches. The pass after
                // approval is the one that can refuse.
                guard let token = pins.token(for: inputs.arguments) else { return }
                let now = await MainActor.run { try? current() }
                if let changed = ErgonContextChanged.between(token, and: now) {
                    pins.clear(inputs.arguments)
                    throw changed
                }
            })
    }
}

/// The context of the pinned write that is running now.
public enum ErgonPinnedContext {
    struct Pin: Sendable {
        let token: ErgonContextToken
        let current: @MainActor @Sendable () throws -> ErgonContextToken?

        @MainActor func verify() throws {
            if let changed = ErgonContextChanged.between(token, and: try? current()) { throw changed }
        }
    }

    @TaskLocal static var pin: Pin?

    /// The token the running write was approved for, or nil outside a pinned write.
    public static var token: ErgonContextToken? { pin?.token }

    /// Throws ``ErgonContextChanged`` if the context is no longer the approved one. Outside a
    /// pinned write it does nothing. Call it with no suspension point before the change.
    @MainActor public static func verify() throws {
        try pin?.verify()
    }
}

/// Tokens of staged writes, by their arguments, between staging and the run.
/// One value per launch, so the run count of an earlier launch never matches this one's.
private let pinLaunch = UUID().uuidString

private final class PinBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: ErgonContextToken] = [:]
    private var count = 0

    /// How many pinned writes of this tool have run in this process.
    var runs: Int { lock.withLock { count } }

    func ran() { lock.withLock { count += 1 } }

    func set(_ token: ErgonContextToken, for arguments: ToolArguments) {
        lock.withLock {
            // Denied writes never clear their entry. They are few, so drop them all now and then.
            if tokens.count >= 64 { tokens.removeAll() }
            tokens[arguments.jsonString] = token
        }
    }

    func token(for arguments: ToolArguments) -> ErgonContextToken? {
        lock.withLock { tokens[arguments.jsonString] }
    }

    func clear(_ arguments: ToolArguments) {
        lock.withLock { tokens[arguments.jsonString] = nil }
    }
}

/// Run `body` on the main thread and wait for it. Staging runs on the main actor already, so this
/// only hops for hosts that prepare a call elsewhere.
private func onMain<T: Sendable>(_ body: @MainActor @Sendable () throws -> T) throws -> T {
    if Thread.isMainThread { return try MainActor.assumeIsolated(body) }
    return try DispatchQueue.main.sync { try MainActor.assumeIsolated(body) }
}
