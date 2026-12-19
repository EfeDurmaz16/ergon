// Turns recorded declarations into candidates with a binding assessment.

struct Assessor {
    let index: TypeIndex
    let mapper: TypeMapper

    let targetModule: String?

    init(files: [FileRecords], targetModule: String? = nil) {
        index = TypeIndex(files: files)
        mapper = TypeMapper(index: index)
        self.targetModule = targetModule
        for member in files.flatMap(\.members) {
            guard member.signature.isStatic, !member.enclosingPath.isEmpty, !member.isUnavailable,
                  member.signature.effectiveAccessLevel != "private", member.signature.effectiveAccessLevel != "fileprivate",
                  member.parameters.allSatisfy({ $0.model.defaultValue != nil }),
                  case let .found(entry) = index.lookup(path: member.enclosingPath, from: [], file: member.file, module: member.moduleHint),
                  case let .named(path, args)? = member.returnType, args.isEmpty,
                  path == ["Self"] || path == entry.container.path || path == [entry.container.path.last ?? ""]
            else { continue }
            index.factories[entry.qualifiedName, default: []].append(FactoryCall(
                name: member.name, isFunction: member.kind == .function, isAsync: member.signature.isAsync,
                isThrowing: member.signature.throwsKind != .none,
                isMainActor: member.signature.attributes.contains("@MainActor")))
        }
        for key in index.factories.keys {
            // Prefer a plain call: no async, no throws, then the shortest name, then by name.
            index.factories[key]?.sort { ($0.isAsync || $0.isThrowing ? 1 : 0, $0.name.count, $0.name) < ($1.isAsync || $1.isThrowing ? 1 : 0, $1.name.count, $1.name) }
        }
    }

    private func crossModuleIssue(module: String?, access: String) -> BindingIssue? {
        guard let targetModule, let module, module != targetModule, access != "public", access != "open" else { return nil }
        return BindingIssue(code: .crossModuleAccess, subject: "declaration",
                            message: "declared in module \(module) with \(access) access, but generated code lives in module \(targetModule)",
                            fix: "make it public, together with its enclosing type, or bind it from module \(module)")
    }

    /// Returns candidates (unsorted, ids not yet disambiguated) and skip counts.
    func assess(files: [FileRecords]) -> (candidates: [Candidate], skipped: [String: Int]) {
        var candidates: [Candidate] = []
        var skipped: [String: Int] = [:]
        for file in files { skipped.merge(file.skipped, uniquingKeysWith: +) }

        let members = files.flatMap(\.members)
        var intentEntries: [TypeEntry] = []
        var plumbing = Set<String>()
        for entry in index.entries where entry.kind != .protocol && entry.kind != .extension {
            if index.isAppIntentsMember(entry) {
                plumbing.insert(entry.qualifiedName)
                if !index.conformances(of: entry, in: appIntentProtocols).isEmpty
                    || entry.container.attributes.contains(where: { $0.hasPrefix("@AppIntent") }) {
                    intentEntries.append(entry)
                }
            }
        }
        var membersByType: [String: [MemberRaw]] = [:]
        for member in members where !member.enclosingPath.isEmpty {
            membersByType[member.enclosingPath.joined(separator: "."), default: []].append(member)
        }

        for entry in intentEntries {
            candidates.append(intentCandidate(entry, members: membersByType[entry.qualifiedName] ?? []))
        }
        for member in members {
            let owner = member.enclosingPath.joined(separator: ".")
            if !owner.isEmpty, isPlumbing(owner, member: member, plumbing: plumbing) {
                skipped["App Intents framework member", default: 0] += 1
                continue
            }
            candidates.append(memberCandidate(member))
        }
        return (candidates, skipped)
    }

    private func isPlumbing(_ owner: String, member: MemberRaw, plumbing: Set<String>) -> Bool {
        if plumbing.contains(owner) { return true }
        if case let .found(entry) = index.lookup(path: member.enclosingPath, from: [], file: member.file, module: member.moduleHint) {
            return plumbing.contains(entry.qualifiedName)
        }
        return false
    }

    // MARK: Members

    private func memberCandidate(_ member: MemberRaw) -> Candidate {
        var issues: [BindingIssue] = []
        let signature = member.signature
        if signature.effectiveAccessLevel == "private" || signature.effectiveAccessLevel == "fileprivate" {
            issues.append(BindingIssue(code: .privateAccess, subject: "declaration",
                                message: "`\(signature.effectiveAccessLevel)` access means generated code in another file cannot call it",
                                fix: signature.accessLevel == "private" || signature.accessLevel == "fileprivate"
                                    ? "make it internal" : "make the enclosing extension or type internal"))
        }
        if let issue = crossModuleIssue(module: member.moduleHint, access: signature.effectiveAccessLevel) {
            issues.append(issue)
        }
        if member.isUnavailable {
            issues.append(BindingIssue(code: .unavailable, subject: "declaration", message: "it is marked unavailable or obsoleted",
                                fix: "bind the declaration that replaced it"))
        }

        // A member the system calls is not a tool, whatever its types are. Say that once, in
        // place of a list of type problems that would suggest it could be fixed.
        let callback = SystemCallbacks.reason(for: member)
        if let callback { issues = [callback] }

        var ignored: [BindingIssue] = []
        let receiver = callback == nil ? mapper.receiver(for: member, issues: &issues) : mapper.receiver(for: member, issues: &ignored)
        let generics = Set(signature.genericParameters.map(\.name)).union(member.enclosingGenericParameters)
        let context = { (subject: String, direction: Direction) in
            MapContext(enclosing: member.enclosingPath, file: member.file, module: member.moduleHint,
                       genericNames: generics, subject: subject, direction: direction)
        }

        var inputs: [BoundInput] = []
        var omitted: [String] = []
        if receiver.strategies.first == .valueInput, let valueType = receiver.valueType {
            inputs.append(BoundInput(name: "self", swiftLabel: nil, type: valueType, required: true))
        }
        var usedNames = Set(inputs.map(\.name))
        for parameter in member.parameters {
            let model = parameter.model
            let subject = "parameter \(model.name)"
            if model.isInout {
                issues.append(BindingIssue(code: .inoutParameter, subject: subject, message: "`inout` parameters write back to the caller",
                                    fix: "wrap it in a function that takes the value and returns the new value"))
                continue
            }
            if model.isVariadic {
                issues.append(BindingIssue(code: .variadicParameter, subject: subject, message: "variadic parameters cannot take a runtime array",
                                    fix: "add an overload that takes an array `[\(model.type.replacingOccurrences(of: "...", with: ""))]`"))
                continue
            }
            switch mapper.map(parameter.type, context(subject, .input)) {
            case let .ok(type):
                // The argument label is the name the developer chose for callers, so a client sees
                // it: `placement` for `placement name:`. A label that is only a preposition (`on`,
                // `for`) or missing (`_`) says nothing alone, so the parameter name stands in.
                var name = model.name
                if let label = model.label, !Self.isConnecting(label) { name = label }
                if usedNames.contains(name) { name = usedNames.contains(model.name) ? (model.label ?? model.name) : model.name }
                usedNames.insert(name)
                inputs.append(BoundInput(name: name, swiftLabel: model.label, type: type,
                                         required: model.defaultValue == nil && !parameter.type.isOptional))
            case let .fail(problem):
                if model.defaultValue != nil || (model.name == "sender" && parameter.type.isOptional) {
                    omitted.append(model.name)
                } else if callback != nil {
                    continue
                } else if let sender = SystemCallbacks.senderIssue(member, parameter: model) {
                    issues.append(sender)
                } else {
                    issues.append(problem)
                }
            }
        }

        var output: ErgonType? = .void
        if let returnType = member.returnType {
            switch mapper.map(returnType, context("return type", .output)) {
            case let .ok(type): output = type
            case let .fail(problem):
                output = nil
                if callback == nil { issues.append(problem) }
            }
        }

        let kind: Candidate.Kind
        switch (member.kind, member.enclosingPath.isEmpty, signature.isStatic) {
        case (.computedProperty, _, _): kind = .computedProperty
        case (.function, true, _): kind = .function
        case (.function, false, true): kind = .staticMethod
        case (.function, false, false): kind = .method
        }

        let qualified = (member.enclosingPath + [member.name]).joined(separator: ".")
        let labels = member.kind == .function ? "(" + member.parameters.map { ($0.model.label ?? "_") + ":" }.joined() + ")" : ""
        var candidate = Candidate(
            id: "\(member.file)#\(qualified)\(labels)", kind: kind, file: member.file,
            line: member.line, column: member.column, moduleHint: member.moduleHint,
            qualifiedName: qualified, conditions: member.conditions, signature: signature, appIntent: nil,
            binding: Binding(status: issues.isEmpty ? .bindable : .notBindable, inputs: issues.isEmpty ? inputs : inputs,
                             omittedParameters: omitted, output: output, receiver: receiver, issues: issues),
            effect: "unknown", effectHints: member.hints,
            docComment: member.docComment.map(UntrustedText.init))
        if !member.liveState.isEmpty { candidate.readsLiveState = member.liveState }
        if !member.silentErrors.isEmpty { candidate.silentErrors = member.silentErrors }
        return candidate
    }

    /// Labels that only connect the argument to the function name.
    static let connectingLabels: Set<String> = [
        "on", "for", "in", "at", "to", "of", "by", "with", "from", "into", "onto", "as", "using", "and", "or", "than",
        "about", "after", "before", "between", "over", "under", "within", "without", "through", "via", "per", "since", "until",
        "then", "matching", "containing", "named", "called", "where", "when", "like",
    ]

    /// `on`, `then`, and compounds that end in a preposition such as `upTo` or `startingAt`.
    static func isConnecting(_ label: String) -> Bool {
        if connectingLabels.contains(label) { return true }
        return ["To", "At", "From", "With", "In", "For", "By", "Of", "On", "Than"].contains { label.hasSuffix($0) }
    }

    // MARK: App Intents

    private func intentCandidate(_ entry: TypeEntry, members: [MemberRaw]) -> Candidate {
        let container = entry.container
        var issues: [BindingIssue] = []
        if container.isPrivate {
            issues.append(BindingIssue(code: .privateAccess, subject: "declaration",
                                message: "the intent type is private or fileprivate, so generated code cannot name it",
                                fix: "make it internal"))
        }
        if let issue = crossModuleIssue(module: container.moduleHint, access: container.accessLevel) {
            issues.append(issue)
        }
        if isUnavailable(container.attributes) {
            issues.append(BindingIssue(code: .unavailable, subject: "declaration", message: "it is marked unavailable or obsoleted",
                                fix: "bind the intent that replaced it"))
        }
        let perform = members.first { $0.name == "perform" && $0.kind == .function && $0.parameters.isEmpty && !$0.signature.isStatic }
        let configurationOnly = index.conformances(of: entry, in: ["WidgetConfigurationIntent", "ControlConfigurationIntent"])
        if perform == nil, !configurationOnly.isEmpty {
            issues.append(BindingIssue(code: .configurationIntent, subject: "declaration",
                                message: "a \(configurationOnly[0]) holds widget or control settings and does nothing when run",
                                fix: "expose the action the widget or control triggers instead"))
        } else if perform == nil {
            issues.append(BindingIssue(code: .intentWithoutPerform, subject: "declaration",
                                message: "`perform()` was not found in the scanned sources",
                                fix: "check that the file declaring perform() is inside the scanned folder"))
        }

        var returnsValue: TypeRef?
        var traits: [String] = []
        if let returnType = perform?.returnType {
            var parts: [TypeRef] = []
            switch returnType {
            case let .someOrAny(_, .composition(items)), let .composition(items): parts = items
            case let .someOrAny(_, single): parts = [single]
            default: parts = [returnType]
            }
            for case let .named(path, args) in parts {
                let short = path.last ?? ""
                if short == "ReturnsValue", let value = args.first { returnsValue = value }
                else if short != "IntentResult" { traits.append(path.joined(separator: ".")) }
            }
        }

        let context = { (subject: String, direction: Direction) in
            MapContext(enclosing: container.path, file: container.file, module: container.moduleHint,
                       genericNames: Set(container.genericParameters), subject: subject, direction: direction)
        }
        var inputs: [BoundInput] = []
        var parameters: [IntentParameter] = []
        var models: [Parameter] = []
        for raw in container.intentParameters {
            let isOptional = raw.type?.isOptional ?? false
            parameters.append(IntentParameter(name: raw.name, type: raw.typeText, title: raw.title, description: raw.description,
                                              isOptional: isOptional, defaultValue: raw.defaultValue,
                                              optionsProvider: raw.optionsProvider, minimum: raw.minimum, maximum: raw.maximum))
            models.append(Parameter(label: raw.name, name: raw.name, type: raw.typeText, defaultValue: raw.defaultValue,
                                    isVariadic: false, isInout: false, attributes: ["@Parameter"]))
            guard let type = raw.type else {
                issues.append(BindingIssue(code: .unsupportedType, subject: "parameter \(raw.name)", message: "the @Parameter has no written type",
                                    fix: "add a type annotation to `\(raw.name)`"))
                continue
            }
            switch mapper.map(type, context("parameter \(raw.name)", .input)) {
            case let .ok(mapped):
                inputs.append(BoundInput(name: raw.name, swiftLabel: raw.name, type: mapped, required: !isOptional && raw.defaultValue == nil))
            case let .fail(problem):
                issues.append(problem)
            }
        }

        var output: ErgonType? = .void
        if let returnsValue {
            switch mapper.map(returnsValue, context("return type", .output)) {
            case let .ok(mapped): output = mapped
            case let .fail(problem):
                output = nil
                issues.append(problem)
            }
        }

        let conformances = index.conformances(of: entry, in: appIntentProtocols)
        let name = container.path.last ?? container.qualifiedName
        var hints = (perform?.hints ?? []).filter { $0.code != .returnsNothing && $0.code != .nameSuggestsWrite }
        if returnsValue == nil {
            hints.insert(EffectHint(code: .intentReturnsNoValue, evidence: perform?.signature.returnType ?? "no perform()", line: perform?.line), at: 0)
        }
        let stem = name.hasSuffix("Intent") ? String(name.dropLast("Intent".count)) : name
        if let verb = writeVerb(stem) { hints.insert(EffectHint(code: .nameSuggestsWrite, evidence: verb, line: nil), at: 0) }
        if conformances.contains("DeleteIntent") { hints.append(EffectHint(code: .destructiveIntentProtocol, evidence: "DeleteIntent", line: nil)) }
        let statics = container.intentStatics
        if statics["openAppWhenRun"] == "true" { hints.append(EffectHint(code: .opensApp, evidence: "openAppWhenRun = true", line: nil)) }
        if let modes = statics["supportedModes"], modes.contains("foreground") {
            hints.append(EffectHint(code: .opensApp, evidence: "supportedModes = \(modes)", line: nil))
        }
        if let policy = statics["authenticationPolicy"], !policy.contains("alwaysAllowed") {
            hints.append(EffectHint(code: .requiresAuthentication, evidence: policy, line: nil))
        }

        let info = AppIntentInfo(
            conformances: conformances, title: statics["title"], description: statics["description"],
            openAppWhenRun: statics["openAppWhenRun"], authenticationPolicy: statics["authenticationPolicy"],
            supportedModes: statics["supportedModes"], isDiscoverable: statics["isDiscoverable"],
            parameters: parameters, performReturnType: perform?.signature.returnType,
            returnsValueType: returnsValue.map(mapper.describe), resultTraits: traits,
            summary: statics["parameterSummary"].flatMap(Self.summarySentence))

        let header = "\(container.kind.rawValue) \(name): \(container.inherited.joined(separator: ", "))"
        let signature = Signature(
            name: name, text: perform.map { header + " { " + $0.signature.text + " }" } ?? header,
            parameters: models, returnType: perform?.signature.returnType,
            isAsync: perform?.signature.isAsync ?? false, throwsKind: perform?.signature.throwsKind ?? .none,
            thrownType: perform?.signature.thrownType, genericParameters: [], whereClause: nil,
            attributes: container.attributes, accessLevel: container.accessLevel,
            effectiveAccessLevel: container.isPrivate ? "fileprivate" : container.accessLevel,
            isStatic: false, isMutating: false, hasSetter: nil)

        return Candidate(
            id: "\(container.file)#\(container.qualifiedName)", kind: .appIntent, file: container.file,
            line: container.line, column: container.column, moduleHint: container.moduleHint,
            qualifiedName: container.qualifiedName, conditions: [], signature: signature, appIntent: info,
            binding: Binding(status: issues.isEmpty ? .bindable : .notBindable, inputs: inputs, omittedParameters: [],
                             output: output,
                             receiver: Receiver(kind: .instance, type: container.qualifiedName, strategies: [.intentInit],
                                                instanceName: nil, valueType: nil, caveat: nil),
                             issues: issues),
            effect: "unknown", effectHints: dedupe(hints), docComment: container.docComment.map(UntrustedText.init))
    }
}

// MARK: - App Intents depth

extension Assessor {
    /// The sentence of a `parameterSummary` written as one `Summary("...")`, with each
    /// `\(\.$name)` as `{name}`. nil for `When` and `Switch`, which pick a sentence at run time.
    static func summarySentence(_ source: String) -> String? {
        guard source.hasPrefix("Summary(\""), let end = source.range(of: "\")", range: source.index(source.startIndex, offsetBy: 9)..<source.endIndex) else {
            return nil
        }
        var text = String(source[source.index(source.startIndex, offsetBy: 9)..<end.lowerBound])
        while let open = text.range(of: "\\(\\.$") {
            guard let close = text.range(of: ")", range: open.upperBound..<text.endIndex) else { return nil }
            text.replaceSubrange(open.lowerBound..<close.upperBound, with: "{" + text[open.upperBound..<close.lowerBound] + "}")
        }
        if text.contains("\\") || text.isEmpty { return nil }
        return text
    }

    /// Marks each input that is an App Entity whose `defaultQuery` is an `EntityStringQuery`.
    func markTextSearch(_ candidates: inout [Candidate]) {
        var known: [String: Bool] = [:]
        for index in candidates.indices {
            let candidate = candidates[index]
            for position in candidate.binding.inputs.indices {
                var type = candidate.binding.inputs[position].type
                if case let .optional(inner) = type { type = inner }
                if case let .array(element) = type { type = element }
                guard case let .entity(name, _) = type else { continue }
                let key = candidate.file + "#" + name
                if known[key] == nil { known[key] = searchesText(entity: name, file: candidate.file, module: candidate.moduleHint) }
                if known[key] == true { candidates[index].binding.inputs[position].textSearch = true }
            }
        }
    }

    private func searchesText(entity name: String, file: String, module: String?) -> Bool {
        let path = name.split(separator: ".").map(String.init)
        guard case let .found(entity) = self.index.lookup(path: path, from: [], file: file, module: module),
              let query = entity.container.intentStatics["defaultQuery"], query.hasSuffix("()") else { return false }
        let queryPath = query.dropLast(2).split(separator: ".").map(String.init)
        guard !queryPath.isEmpty,
              case let .found(entry) = self.index.lookup(path: queryPath, from: entity.container.path, file: entity.container.file,
                                                         module: entity.container.moduleHint) else { return false }
        return !self.index.conformances(of: entry, in: ["EntityStringQuery"]).isEmpty
    }
}

extension Assessor {
    /// Gives each thin candidate a description built from its declaration and its owner's doc comment.
    func proposeDescriptions(_ candidates: inout [Candidate]) {
        for index in candidates.indices where candidates[index].thinDescription != nil {
            let candidate = candidates[index]
            var ownerDoc: String?
            let owner = candidate.qualifiedName.split(separator: ".").dropLast().map(String.init)
            if candidate.kind != .appIntent, !owner.isEmpty,
               case let .found(entry) = self.index.lookup(path: owner, from: [], file: candidate.file, module: candidate.moduleHint) {
                ownerDoc = entry.container.docComment
            }
            Descriptions.propose(for: &candidates[index], ownerDoc: ownerDoc)
        }
    }
}
