/// Follows calls inside the scanned sources so that a member which only forwards to another one
/// carries the evidence found there. Two calls deep, by name: nothing is compiled, so a call is
/// matched to the members that share its name and argument count.
///
/// Like every hint this is evidence for the developer, never a read or write decision.
enum CallEffects {
    /// Hints that describe the callee itself, not what calling it does to the caller.
    private static let own: Set<EffectHint.Code> = [.returnsNothing, .nameSuggestsWrite, .mutating, .intentReturnsNoValue]

    /// Calls made for bookkeeping, whose effect stays inside the process and is not what a
    /// developer means by "changes something".
    private static let quiet: Set<String> = [
        "print", "debugPrint", "dump", "assert", "assertionFailure", "precondition", "preconditionFailure", "fatalError", "NSLog",
        "os_log", "log", "debug", "info", "notice", "warning", "error", "fault", "trace", "critical", "lock", "unlock", "withLock",
        "wait", "signal", "enter", "leave", "async", "asyncAfter", "sync", "run", "sleep", "yield", "cancel", "invalidate",
        "withAnimation", "withTransaction", "withExtendedLifetime", "resume", "finish", "fulfill", "measure", "signpost",
    ]
    private static let quietRoots: Set<String> = ["Task", "DispatchQueue", "MainActor", "Logger", "logger", "log", "os", "OperationQueue",
                                                  "RunLoop", "Thread", "XCTAssert", "super"]

    static func follow(_ files: inout [FileRecords]) {
        struct Place: Hashable { var file: Int; var member: Int }
        var byName: [String: [Place]] = [:]
        for (fileIndex, file) in files.enumerated() {
            // Computed properties too: a getter can do more than read.
            for (memberIndex, member) in file.members.enumerated() {
                byName[member.name, default: []].append(Place(file: fileIndex, member: memberIndex))
            }
        }
        func member(_ place: Place) -> MemberRaw { files[place.file].members[place.member] }

        func targets(of call: CallRaw, from caller: MemberRaw) -> [Place] {
            let named = (byName[call.name] ?? []).filter { member($0).parameters.count >= call.argumentCount - 1 && member($0).parameters.count <= call.argumentCount + 3 }
            switch call.receiver {
            case .local: return []
            case .own:
                let same = named.filter { member($0).enclosingPath == caller.enclosingPath }
                return same.isEmpty ? named.filter { member($0).enclosingPath.isEmpty } : same
            case let .type(type):
                return named.filter { member($0).enclosingPath.last == type }
            case .other:
                // A receiver scan cannot type. A name shared by many types says nothing.
                return named.count <= 3 ? named : []
            }
        }

        // First the calls nothing in the sources explains.
        for fileIndex in files.indices {
            for memberIndex in files[fileIndex].members.indices {
                let caller = files[fileIndex].members[memberIndex]
                var added: [EffectHint] = []
                for call in caller.calls where call.discarded && call.receiver != .local && !call.viaLocal {
                    guard targets(of: call, from: caller).isEmpty else { continue }
                    // Already named by a more exact hint on the same line.
                    if caller.hints.contains(where: { $0.line == call.line }) { continue }
                    if quiet.contains(call.name) || call.root.map(quietRoots.contains) ?? false { continue }
                    if call.callee.first?.isUppercase == true, !call.callee.contains(".") { continue }  // `Thing(...)` built and dropped
                    // A chain that starts from a value made on the spot, as in `Text("a").font(.body)`.
                    if call.receiver == .other, call.root == nil { continue }
                    added.append(EffectHint(code: .callsForEffect, evidence: call.callee, line: call.line))
                    if added.count == 3 { break }
                }
                if !added.isEmpty { files[fileIndex].members[memberIndex].hints = dedupe(caller.hints + added) }
            }
        }

        // Then what the callees show, twice, so a chain of two forwards is covered.
        for _ in 0..<2 {
            var next: [Place: [EffectHint]] = [:]
            for fileIndex in files.indices {
                for memberIndex in files[fileIndex].members.indices {
                    let caller = files[fileIndex].members[memberIndex]
                    var added: [EffectHint] = []
                    for call in caller.calls {
                        for target in targets(of: call, from: caller) where target != Place(file: fileIndex, member: memberIndex) {
                            for hint in member(target).hints where !own.contains(hint.code) {
                                // A callee that changes its own state changes the caller's world only
                                // when it is the caller's object or a shared one.
                                if hint.code == .assignsState, call.receiver == .local { continue }
                                let through = hint.evidence.hasPrefix("through ") ? hint.evidence : "through \(call.name): \(hint.evidence)"
                                added.append(EffectHint(code: hint.code, evidence: through, line: call.line))
                            }
                        }
                    }
                    if !added.isEmpty { next[Place(file: fileIndex, member: memberIndex)] = added }
                }
            }
            for (place, added) in next {
                let current = files[place.file].members[place.member].hints
                // One line per kind of effect is enough to make the developer look.
                var have = Set(current.map(\.code))
                var kept: [EffectHint] = []
                for hint in added where have.insert(hint.code).inserted { kept.append(hint) }
                files[place.file].members[place.member].hints = dedupe(current + kept)
            }
        }
    }
}
