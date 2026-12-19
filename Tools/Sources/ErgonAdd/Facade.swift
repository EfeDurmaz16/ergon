import ErgonScan
import Foundation

/// What `ergon facade new` is asked to write.
public struct FacadeRequest: Sendable {
    /// The function's name, which becomes the tool's default name.
    public var name: String
    /// A holder or surface id from `ergon facade`.
    public var over: String?
    /// A candidate scan could not bind, whose signature the facade keeps.
    public var from: String?
    /// The parameter clause as Swift, such as `project: String, limit: Int = 10`.
    public var parameters: String?
    public var returns: String?
    public var isWrite: Bool
    /// Where to write, relative to the project. Default: beside the holder.
    public var file: String?
    /// The module generated code goes into, when known.
    public var targetModule: String?
    /// For a write: the name of a read to write beside it, which shows what the write did.
    public var pairedRead: String? = nil
    /// Over a command list: one fixed command, so the tool takes no name.
    public var command: String? = nil
    /// Over a keyed store: the key to read.
    public var key: String? = nil
    /// With `from`: `parameter=expression` pairs. The parameter leaves the tool's arguments and
    /// the call passes the expression, for a protocol or key-enum parameter a client cannot send.
    public var fixed: [String] = []
    /// `--through`: which of the app's ways to the member's owner to use, as in `existingAccount`.
    public var through: String? = nil
    /// `--accept-effect`: write a read over a member although scan saw signs that it changes something.
    public var acceptEffect = false

    public init(name: String, over: String? = nil, from: String? = nil, parameters: String? = nil, returns: String? = nil,
                isWrite: Bool = false, file: String? = nil, targetModule: String? = nil, pairedRead: String? = nil,
                command: String? = nil, key: String? = nil, fixed: [String] = [], acceptEffect: Bool = false) {
        self.command = command; self.key = key; self.fixed = fixed; self.acceptEffect = acceptEffect
        self.name = name; self.over = over; self.from = from; self.parameters = parameters; self.returns = returns
        self.isWrite = isWrite; self.file = file; self.targetModule = targetModule; self.pairedRead = pairedRead
    }
}

/// One facade function, ready to write.
public struct FacadePlan: Sendable, Equatable {
    /// Relative to the project root.
    public var path: String
    public var isNewFile: Bool
    /// The whole file after the change.
    public var text: String
    /// Only the function, as it was added.
    public var function: String
    /// The id `ergon add` takes for it.
    public var candidateID: String
    public var enumName: String
    /// True while a `<#...#>` spot is left for the developer.
    public var hasPlaceholder: Bool
    /// `input=a|b|c` for an argument with a closed set of values.
    public var limits: [String]
    /// The body reads an object only the running app has.
    public var needsApp: Bool
    /// What was decided and why, one line each, for the developer to read.
    public var notes: [String]
    /// The `ergon add` id of the read written beside a write, when one was asked for.
    public var pairedReadID: String? = nil
}

public enum Facade {
    public static let placeholderOpen = "<#"

    public static func enumName(app: String) -> String {
        let letters = app.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        return (letters.first?.isNumber == false ? letters : "App" + letters) + "Answers"
    }

    /// Plans one facade function. Reads `existing` (the facade file's text, nil when there is
    /// none) and writes nothing.
    public static func plan(_ request: FacadeRequest, app: String, surfaces: AppSurfaces, report: ScanReport, existing: (path: String, text: String)?)
        throws -> FacadePlan {
        guard request.name.range(of: "^[a-z][A-Za-z0-9]{0,62}$", options: .regularExpression) != nil else {
            throw AddError("A facade function name starts with a lowercase letter and uses only letters and digits: \(request.name).")
        }
        let enumName = enumName(app: app)
        // The name goes into string literals and doc lines of the file.
        let app = String(app.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || " -_.".unicodeScalars.contains($0) }.prefix(60))
        var notes: [String] = []
        // `commands:Command/list-panes`: one command of a command server (MoreFacades.swift).
        var request = request
        let command: String?
        (request.over, command) = MoreFacades.split(request.over)
        var holder = try request.over.flatMap { id -> Holder? in
            if let found = surfaces.holders.first(where: { $0.id == id }) { return found }
            if surfaces.surfaces.contains(where: { $0.id == id }) { return nil }
            throw AddError("Nothing with the id \(id). `ergon facade` lists what the app keeps and answers to.")
        }
        let surface = request.over.flatMap { id in surfaces.surfaces.first { $0.id == id } }
        let source = try request.from.map { id -> Candidate in
            guard let found = report.candidates.first(where: { $0.id == id }) else {
                throw AddError("No candidate with id \(id). `ergon scan --all` lists ids.")
            }
            return found
        }
        // A member of a type the app keeps: its own holder is the natural receiver.
        if holder == nil, let source, !source.signature.isStatic {
            let owner = source.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
            holder = surfaces.holders.first { $0.type == owner }
            if let holder { notes.append("Runs on \(holder.expression), the \(owner) the app keeps.") }
        }

        var limits: [String] = []
        var needsApp = holder != nil
        var body: [String]
        var parameters = request.parameters ?? ""
        var returns = request.returns
        var effects = ""
        var extra: [String] = []
        var doc = "<#What this returns or changes, and when an AI client should call it.#>"

        if let surface, surface.kind == .commandList, let type = surface.type {
            // One tool for the app's own list of commands, by name.
            let names = surface.names ?? []
            let nameOf = surface.rawString == true ? "$0.rawValue" : "\"\\($0)\""
            // The app's own list of what applies now beats every case the enum declares.
            let listBody = surface.runtimeList.map { "\($0).map { \(nameOf) }" } ?? "[" + names.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
            if let list = surface.runtimeList { notes.append("Names come from \(list), the app's own list of the commands that apply now.") }
            let run = surface.runner.map { "command.\($0)()" } ?? "<#run `command` the way the app does#>"
            needsApp = request.isWrite || surface.runtimeList != nil
            if !request.isWrite {
                // A read over a command list is the list itself.
                parameters = ""
                returns = "[String]"
                doc = "Lists the \(type) commands \(app) can run\(surface.runtimeList == nil ? "" : " right now")."
                body = ["return " + listBody]
            } else if let fixed = request.command {
                guard names.contains(fixed) else {
                    throw AddError("\(type) has no command named \(fixed). It has: \(names.joined(separator: ", ")).")
                }
                parameters = ""
                returns = "String"
                doc = "Runs \(app)'s \(fixed) command."
                body = ["let command = \(type).\(fixed)", run, "return \"Asked \(app) to run \(fixed).\""]
            } else {
                parameters = "_ name: String"
                returns = "String"
                effects = " throws"
                doc = "Runs one of \(app)'s \(type) commands by name. \(request.name)Names lists the names."
                if !names.isEmpty, names.joined(separator: "|").count <= 1500 {
                    limits.append("name=" + names.joined(separator: "|"))
                    notes.append("The argument is limited to the \(names.count) names in \(type), so a wrong name is refused before anyone is asked to approve it.")
                }
                if surface.rawString == true || surface.lookup != nil, let lookup = surface.lookup {
                    body = ["guard let command = \(lookup) else { throw UnknownName(name: name) }"]
                } else {
                    // No raw value to look a name up by: one line for each case.
                    body = ["let command: \(type)", "switch name {"] + names.map { "case \"\($0)\": command = .\($0)" }
                        + ["default: throw UnknownName(name: name)", "}"]
                }
                if let list = surface.runtimeList { body.append("guard \(list).contains(command) else { throw UnknownName(name: name) }") }
                body += [run, "return \"Asked \(app) to run \\(name).\""]
                extra = ["    /// The names \(request.name) accepts.", "    static func \(request.name)Names() -> [String] {", "        " + listBody, "    }", ""]
            }
            if request.isWrite, request.pairedRead == nil { notes.append("A command that is posted and handled later returns before anything happened. Say how a caller can check: pair it with a read and name that read in the doc comment.") }
        } else if let surface, surface.kind == .notification || surface.kind == .urlHandler, !request.isWrite {
            throw AddError("A facade over \(surface.id) makes the app do something, so it is a write: pass --write. A write asks the user before it runs.")
        } else if let surface, surface.kind == .notification, let posted = surface.lookup {
            // The app already acts on this name when another program posts it.
            effects = ""
            doc = "Asks \(app) to do what it does when \(posted) is posted. <#Say what that is, and how a caller can check it happened.#>"
            let name = posted.hasPrefix("\"") ? "Notification.Name(\(posted))" : posted.hasPrefix(".") ? "Notification.Name\(posted)" : posted
            body = ["DistributedNotificationCenter.default().postNotificationName(\(name), object: nil, userInfo: nil, deliverImmediately: true)"]
            if returns != nil { body.append("return <#what to tell the caller#>") }
            needsApp = true
            notes.append("Posting returns before the app has acted, and nothing comes back. Pair it with a read (--paired-read <name>) that shows the result.")
        } else if let surface, surface.kind == .urlHandler {
            // What a link into the app can do, called directly so no other app or window is involved.
            let handler = surface.id.dropFirst(4).split(separator: ".").last.map(String.init) ?? "handle"
            let owner = surface.id.dropFirst(4).split(separator: ".").dropLast().joined(separator: ".")
            holder = surfaces.holders.first { $0.type == owner }
            parameters = request.parameters ?? "_ link: String"
            effects = " throws"
            doc = "Does what opening a \(app) link does. <#List the links the app accepts and what each one does.#>"
            body = ["guard let url = URL(string: link), <#the scheme and host the app accepts#> else { throw UnknownName(name: link) }",
                    "\(holder == nil ? "<#the \(owner.isEmpty ? "object" : owner) that handles links#>" : "source").\(handler)(<#the arguments \(handler) takes, built from `url`#>)"]
            if returns != nil { body.append("return <#what to tell the caller#>") }
            needsApp = true
            notes.append("The handler is called directly, so macOS does not bring the app forward. Limit `link` to the commands you want a client to have: a URL handler often accepts more than that.")
        } else if let surface, let pieces = try MoreFacades.pieces(surface, request: request, command: command ?? request.command, app: app, existing: existing?.text) {
            // A command server or a notification the app posts to itself (MoreFacades.swift).
            (parameters, returns, effects, doc, body, extra) = (pieces.parameters, pieces.returns, pieces.effects, pieces.doc, pieces.body, pieces.extra)
            limits += pieces.limits
            notes += pieces.notes
            needsApp = true
        } else if let source {
            // The facade is another door to the same member, so what scan saw there counts here.
            // A completion handler function returns nothing by itself; the facade returns its value.
            let takesCallback = source.signature.parameters.last.map { $0.type.contains("->") } ?? false
            let signs = source.effectHints.filter { !(takesCallback && $0.code == .returnsNothing) }
            if !request.isWrite, !request.acceptEffect, let hint = signs.first {
                throw AddError("""
                    Scan saw signs that \(source.qualifiedName) changes something: \(hint.code.rawValue) (\(hint.evidence)). \
                    A facade over it is refused as a read for the same reason `ergon add --read` is. Pass --write, or --accept-effect if you have \
                    read the code and it only reads.
                    """)
            }
            if !request.isWrite, !signs.isEmpty {
                notes.append("Added as a read although scan saw \(signs.map(\.code.rawValue).joined(separator: ", ")) in \(source.qualifiedName) (--accept-effect).")
            }
            doc = source.docComment?.text.split(separator: "\n").first.map(String.init) ?? doc
            let signature = source.signature
            var kept = signature.parameters
            var completion: Parameter?
            if let last = kept.last, last.type.contains("->"), last.type.hasSuffix("Void") || last.type.hasSuffix("()") {
                completion = last
                kept.removeLast()
            }
            // An app record cannot cross to a client: it becomes an id, looked up on what the app keeps.
            var lookups: [String] = []
            var clauses: [String] = []
            func isRecord(_ type: String) -> Bool {
                let core = AppSurfaces.core(type)
                return !AppSurfaces.plainTypes.contains(core) && (surfaces.records[core] != nil || surfaces.paths[core] != nil)
            }
            let ownerName = source.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
            func finder(_ type: String) -> HolderPath? {
                (surfaces.paths["\(ownerName)>\(AppSurfaces.core(type))"] ?? surfaces.paths[AppSurfaces.core(type)])?.first { $0.parameters?.count == 1 && $0.parameters?.first.map { AppSurfaces.core($0.type) == "String" } == true }
            }
            func call(_ path: HolderPath, _ argument: String) -> String {
                let label = path.parameters?.first?.label.map { "\($0): " } ?? ""
                return (path.isThrowing ? "try " : "") + "\(path.expression)(\(label)\(argument))"
            }
            var fixedValues: [String: String] = [:]
            for pair in request.fixed {
                guard let equals = pair.firstIndex(of: "="), kept.contains(where: { $0.name == pair[..<equals] || $0.label.map { $0 == pair[..<equals] } == true }) else {
                    throw AddError("--fix takes parameter=expression for a parameter of the function: \(pair). It has: \(kept.map(\.name).joined(separator: ", ")).")
                }
                let named = kept.first { $0.name == pair[..<equals] || $0.label.map { $0 == pair[..<equals] } == true }!
                fixedValues[named.name] = String(pair[pair.index(after: equals)...])
            }
            for parameter in kept {
                if let value = fixedValues[parameter.name] {
                    lookups.append("let \(parameter.name): \(parameter.type.replacingOccurrences(of: "@escaping ", with: "")) = \(value)")
                    continue
                }
                let label = parameter.label.map { $0 == parameter.name ? $0 : "\($0) \(parameter.name)" } ?? "_ \(parameter.name)"
                guard isRecord(parameter.type) else {
                    clauses.append("\(label): \(parameter.type)" + (parameter.defaultValue.map { " = \($0)" } ?? ""))
                    continue
                }
                let core = AppSurfaces.core(parameter.type)
                let many = parameter.type != core && !parameter.type.hasSuffix("?")
                let single = many && parameter.name.hasSuffix("s") && parameter.name.count > 3 ? String(parameter.name.dropLast()) : parameter.name
                let idName = single + (many ? "IDs" : "ID")
                clauses.append("\(idName): \(many ? "[String]" : "String")")
                let find = finder(parameter.type)
                if many {
                    let one = find.map { call($0, "$0") } ?? "<#the \(core) with the id $0#>"
                    let wrap = parameter.type.hasPrefix("Set<") ? "Set(" : "("
                    lookups.append("let \(parameter.name) = \(wrap)\((find?.isThrowing == true ? "try " : ""))\(idName).compactMap { \(one) })")
                } else if let find {
                    lookups.append("guard let \(parameter.name) = \(call(find, idName)) else { throw UnknownName(name: \(idName)) }")
                } else {
                    lookups.append("guard let \(parameter.name) = <#the \(core) with the id `\(idName)`#> else { throw UnknownName(name: \(idName)) }")
                }
                notes.append("\(parameter.name) holds the app's \(core), which a client cannot send. The tool takes \(idName) and looks it up\(find == nil ? "; fill in the lookup" : " with \(find!.expression)"). Have a read return the same ids.")
            }
            parameters = request.parameters ?? clauses.joined(separator: ", ")
            let arguments = kept.map { ($0.label.map { "\($0): " } ?? "") + $0.name }
            let owner = source.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
            // No kept object of the owner's type: reach one through an object the app does keep.
            if holder == nil, !signature.isStatic, let reach = surfaces.paths[AppSurfaces.core(owner)], !reach.isEmpty {
                // One rule, the same on every run: the way asked for with --through, else the first
                // property in source order, else the first lookup. The others are listed in a note.
                var path = reach.first { $0.parameters == nil } ?? reach[0]
                if let through = request.through {
                    guard let asked = reach.first(where: { $0.expression == through || $0.expression.hasSuffix("." + through) }) else {
                        throw AddError("The app has no way to a \(owner) named \(through). It has: \(reach.map(\.expression).joined(separator: ", ")).")
                    }
                    path = asked
                }
                var expression = path.expression
                if let needs = path.parameters {
                    for parameter in needs { clauses.insert("\(parameter.name): \(parameter.type)", at: 0) }
                    parameters = request.parameters ?? clauses.joined(separator: ", ")
                    expression = (path.isThrowing ? "try " : "") + "\(path.expression)(" + needs.map { ($0.label.map { "\($0): " } ?? "") + $0.name }.joined(separator: ", ") + ")"
                }
                lookups.insert(path.isOptional ? "guard let source = \(expression) else { throw NotReady() }" : "let source = \(expression)", at: 0)
                needsApp = true
                let others = reach.filter { $0 != path }.map { $0.expression + ($0.parameters == nil ? "" : "(...)") }
                notes.append("Runs on \(path.expression)\(path.parameters == nil ? "" : "(...)"), the \(owner) the app keeps." + (others.isEmpty ? "" : " Other ways to one: \(others.joined(separator: ", ")).")) 
            }
            let reached = lookups.contains { $0.contains(" source = ") }
            let receiver = signature.isStatic ? owner : (holder == nil && !reached) ? "<#the \(owner) the app keeps#>" : "source"
            let target = owner.isEmpty ? signature.name : "\(receiver).\(signature.name)"
            let tryAwait = (signature.throwsKind != .none ? "try " : "") + (signature.isAsync ? "await " : "")
            if let completion {
                // A callback API, wrapped so the tool call waits for the answer.
                let shape = callback(completion.type)
                returns = request.returns ?? shape.value
                effects = " async" + (shape.throwing ? " throws" : "")
                let label = completion.label.map { "\($0): " } ?? ""
                let call = "\(target)(" + (arguments + ["\(label){ \(shape.resume) }"]).joined(separator: ", ") + ")"
                body = ["\(shape.throwing ? "try " : "")await \(shape.throwing ? "withCheckedThrowingContinuation" : "withCheckedContinuation") { continuation in", "    \(call)", "}"]
                if returns != nil { body[0] = "return " + body[0] }
                // A record delivered by the callback becomes its plain fields too.
                if request.returns == nil, let written = shape.value, case let core = AppSurfaces.core(written), written == core,
                   !AppSurfaces.plainTypes.contains(core), let fields = surfaces.records[core] {
                    let summary = core.split(separator: ".").last.map(String.init)! + "Summary"
                    returns = summary
                    body[0] = "let found: \(core) = " + body[0].dropFirst("return ".count)
                    body.append("return \(summary)(" + fields.map { "\($0.name): found.\($0.name)" }.joined(separator: ", ") + ")")
                    if existing?.text.contains("struct \(summary)") != true {
                        extra = ["    /// The plain fields of a \(core), as a client sees one.", "    struct \(summary): Codable, Sendable {"]
                            + fields.map { "        var \($0.name): \($0.type)" } + ["    }", ""]
                    }
                    notes.append("\(core) is an app record, so the tool returns \(summary) with its plain fields (\(fields.map(\.name).joined(separator: ", "))). Remove what a client should not see.")
                }
                notes.append("The callback is wrapped in a continuation, so the tool call returns the value the callback delivers.")
            } else {
                returns = request.returns ?? signature.returnType.flatMap { $0 == "Void" || $0 == "()" ? nil : $0 }
                effects = (signature.isAsync ? " async" : "") + (signature.throwsKind != .none ? " throws" : "")
                let call = source.kind == .computedProperty ? target : "\(target)(\(arguments.joined(separator: ", ")))"
                body = [(returns == nil ? "" : "return ") + tryAwait + call]
                // A record result becomes a small Codable struct of its plain fields.
                if request.returns == nil, let written = signature.returnType, case let core = AppSurfaces.core(written),
                   !AppSurfaces.plainTypes.contains(core), let fields = surfaces.records[core] {
                    let summary = core.split(separator: ".").last.map(String.init)! + "Summary"
                    let make = "\(summary)(" + fields.map { "\($0.name): $0.\($0.name)" }.joined(separator: ", ") + ")"
                    let optional = written.hasSuffix("?")
                    let many = written != core && !optional
                    returns = many ? "[\(summary)]" : optional ? "\(summary)?" : summary
                    body = ["let found = " + tryAwait + call, many || optional ? "return found.map { \(make) }" : "return \(make.replacingOccurrences(of: "$0.", with: "found."))"]
                    if existing?.text.contains("struct \(summary)") != true {
                        extra = ["    /// The plain fields of a \(core), as a client sees one.", "    struct \(summary): Codable, Sendable {"]
                            + fields.map { "        var \($0.name): \($0.type)" } + ["    }", ""]
                    }
                    notes.append("\(core) is an app record, so the tool returns \(summary) with its plain fields (\(fields.map(\.name).joined(separator: ", "))). Remove what a client should not see.")
                }
            }
            if !lookups.isEmpty {
                body = lookups + body
                if lookups.contains(where: { $0.contains("throw ") || $0.contains("try ") }), !effects.contains("throws") { effects += " throws" }
            }
            // A parameter no client can send and nothing was fixed for: say how to fix it.
            for parameter in kept where fixedValues[parameter.name] == nil && !isRecord(parameter.type) {
                let core = AppSurfaces.core(parameter.type)
                if !AppSurfaces.plainTypes.contains(core), source.binding.issues.contains(where: { $0.subject.contains(parameter.name) }) {
                    notes.append("\(parameter.name) is a \(parameter.type), which a client cannot send. Give it one value with --fix '\(parameter.name)=<expression>', or change it to a plain type in --params.")
                }
            }
            let flattened = !lookups.isEmpty || !extra.isEmpty || body.joined().contains("Summary(")
            for issue in source.binding.issues where issue.code != .needsReceiver && issue.code != .closureParameter
                && !(flattened && (issue.code == .notCodable || issue.code == .unsupportedType)) {
                notes.append("Scan's reason still stands for the facade's own signature (\(issue.code.rawValue): \(issue.message)). Change the parameters or the return type to plain values.")
            }
        } else if let key = request.key {
            guard let holder, let found = holder.keys?.first(where: { $0.key == key }) else {
                let known = holder?.keys?.map(\.key).joined(separator: ", ") ?? ""
                throw AddError("No read of the key \(key) was found on \(request.over ?? "that object")." + (known.isEmpty ? "" : " Keys read in the source: \(known)."))
            }
            // Copied from where the app reads the same key, so the default and the type match.
            returns = request.returns ?? found.type ?? "<#the type stored under \(key)#>"
            doc = "Returns \(app)'s \(key) value. <#Say what the value means and when to ask for it.#>"
            body = ["return " + found.call]
            if let parts = found.parts {
                // The key is built from names: each is an argument, text unless you change it.
                parameters = request.parameters ?? parts.map { "\($0): String" }.joined(separator: ", ")
                notes.append("The key is built from \(parts.joined(separator: ", ")), so each is an argument. They are text here: change a type that is not, and limit them to the values the app uses (--limit).")
            }
            notes.append("The read is copied from the app's own call for this key. Check that the key holds what the description says.")
        } else {
            body = ["<#Read what you need from `source` and return it.#>"]
            if returns == nil, !request.isWrite { returns = "<#Result#>" }
            // A kept object, or a list of them, whose type has plain fields: the read is those fields.
            if !request.isWrite, request.returns == nil, let holder, let written = holder.type, case let core = AppSurfaces.core(written),
               let fields = surfaces.records[core] {
                let summary = core.split(separator: ".").last.map(String.init)! + "Summary"
                let many = written.hasPrefix("[") || written.hasPrefix("Set<") || written.hasPrefix("Array<")
                returns = many ? "[\(summary)]" : summary
                let make = "\(summary)(" + fields.map { "\($0.name): $0.\($0.name)" }.joined(separator: ", ") + ")"
                body = [many ? "return source.map { \(make) }" : "return \(make.replacingOccurrences(of: "$0.", with: "source."))"]
                doc = "Lists \(app)'s \(holder.expression)\(many ? "" : " values"). <#Say what each one is and when to ask.#>"
                if existing?.text.contains("struct \(summary)") != true {
                    extra = ["    /// The plain fields of a \(core), as a client sees one.", "    struct \(summary): Codable, Sendable {"]
                        + fields.map { "        var \($0.name): \($0.type)" } + ["    }", ""]
                }
                notes.append("\(core) is an app type, so the tool returns \(summary) with its plain fields (\(fields.map(\.name).joined(separator: ", "))). Remove what a client should not see.")
            }
            if let keys = holder?.keys, !keys.isEmpty {
                notes.append("\(holder?.expression ?? "It") is read by key. Pass --key <key> to write the read: \(keys.prefix(12).map(\.key).joined(separator: ", "))\(keys.count > 12 ? ", ..." : "").")
            }
        }

        if let holder, request.key == nil, body.joined().contains("source") || source == nil {
            if holder.kind == .delegate {
                effects = effects.contains("throws") ? effects : effects + " throws"
                body.insert("guard let source = \(holder.expression) else { throw NotReady() }", at: 0)
            } else {
                body.insert("let source = \(holder.expression)", at: 0)
            }
        }
        // A write that returns nothing leaves a client guessing: write the read that shows the result.
        var paired: [String] = []
        if let read = request.pairedRead {
            guard request.isWrite else { throw AddError("--paired-read goes with --write: it names the read that shows what the write did.") }
            guard read != request.name, read.range(of: "^[a-z][A-Za-z0-9]{0,62}$", options: .regularExpression) != nil else {
                throw AddError("The paired read needs its own name, starting with a lowercase letter: \(read).")
            }
            doc += " Returns before the result can be seen: call \(read) afterwards to check."
            paired = ["    /// <#What this shows.#> Call it after \(request.name) to see what changed.",
                      "    @MainActor PLACEHOLDER_ACCESSstatic func \(read)()\(holder?.kind == .delegate ? " throws" : "") -> <#Result#> {"]
            if let holder {
                paired.append(holder.kind == .delegate ? "        guard let source = \(holder.expression) else { throw NotReady() }" : "        let source = \(holder.expression)")
            }
            paired += ["        <#Return the state \(request.name) changes.#>", "    }", ""]
            // The read is already in the file: name it, do not write it twice.
            if existing?.text.contains("func \(read)(") == true { paired = [] }
        } else if request.isWrite, returns == nil {
            notes.append("This write returns nothing, so a client cannot tell whether it worked. Add --paired-read <name> to write the read that shows the result, or return a sentence that says what changed.")
        }

        // The facade lives with the object it calls and is public when generated code is elsewhere.
        let anchor = holder.map { ($0.file, $0.module) } ?? surface.map { ($0.file, $0.module) } ?? source.map { ($0.file, $0.moduleHint) }
        let anchorModule = anchor?.1
        let isPublic = anchorModule != nil && request.targetModule != nil && anchorModule != request.targetModule
        if isPublic, let anchorModule, let target = request.targetModule {
            notes.append("The file goes in module \(anchorModule), which owns what it calls. It is public because generated code lands in \(target), which must import \(anchorModule).")
        }
        let access = isPublic ? "public " : ""
        let folder = anchor.map { ($0.0 as NSString).deletingLastPathComponent } ?? ""
        let path = request.file ?? existing?.path ?? (folder.isEmpty ? "\(enumName).swift" : "\(folder)/\(enumName).swift")

        var function = ["    /// \(doc)"]
        function.append("    @MainActor \(access)static func \(request.name)(\(parameters))\(effects)\(returns.map { " -> \($0)" } ?? "") {")
        function += body.map { "        " + $0 }
        function.append("    }")
        let functionText = (extra.map { $0.replacingOccurrences(of: "    static func", with: "    @MainActor \(access)static func") }
            + paired.map { $0.replacingOccurrences(of: "PLACEHOLDER_ACCESS", with: access) } + function).joined(separator: "\n")

        var text: String
        if let existing, existing.text.contains("enum \(enumName)") {
            guard !existing.text.contains("func \(request.name)(") else {
                throw AddError("\(enumName) already has a function named \(request.name). Pick another name or edit it in \(existing.path).")
            }
            // Before the enum's own closing brace, which need not be the file's last one.
            guard let opening = existing.text.range(of: "enum \(enumName)"), let open = existing.text[opening.upperBound...].firstIndex(of: "{") else {
                throw AddError("\(existing.path) has no body for `enum \(enumName)` to add to.")
            }
            var depth = 0
            var close: String.Index?
            for index in existing.text[open...].indices {
                if existing.text[index] == "{" { depth += 1 }
                if existing.text[index] == "}" { depth -= 1; if depth == 0 { close = index; break } }
            }
            guard let close, existing.text[existing.text.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AddError("`enum \(enumName)` is not the last thing in \(existing.path), so the function was not added. Move what follows it above the enum, or pass --file.")
            }
            text = String(existing.text[..<close]).trimmingCharacters(in: .newlines) + "\n\n" + functionText + "\n}\n"
        } else {
            // A file named with --file that has no facade yet: the enum goes at its end. This is
            // how a classic Xcode project gets a facade without a new file to add to the target.
            if let existing, request.file == nil {
                throw AddError("\(existing.path) exists and does not declare `enum \(enumName)`. Pass --file to write somewhere else.")
            }
            var imports = ["Foundation"]
            for name in (anchor.flatMap { surfaces.imports[$0.0] } ?? []) where !imports.contains(name) && name != "SwiftUI" { imports.append(name) }
            if holder?.kind == .delegate, !imports.contains("AppKit") { imports.append("AppKit") }
            var lines = imports.sorted().map { "import \($0)" } + [""]
            if let existing {
                lines = [existing.text.trimmingCharacters(in: .newlines), ""]
                if !existing.text.contains("import Foundation") && !existing.text.contains("import AppKit") && !existing.text.contains("import SwiftUI") {
                    lines.insert("import Foundation", at: 0)
                }
                notes.append("\(enumName) is added at the end of \(existing.path), which the project already compiles.")
            }
            lines.append("/// What an AI client may ask \(app). Each function is bound with `ergon add` and reaches an")
            lines.append("/// object the app already keeps, so it answers from the running app.")
            lines.append("\(access)enum \(enumName) {")
            lines.append("    /// The app has not finished starting.")
            lines.append("    struct NotReady: LocalizedError {")
            lines.append("        var errorDescription: String? { \"\(app) is not ready yet. Try again in a moment.\" }")
            lines.append("    }")
            lines.append("")
            lines.append("    /// A name the app does not have.")
            lines.append("    struct UnknownName: LocalizedError {")
            lines.append("        var name: String")
            lines.append("        var errorDescription: String? { \"\(app) has nothing named \\(name).\" }")
            lines.append("    }")
            lines.append("")
            text = lines.joined(separator: "\n") + "\n" + functionText + "\n}\n"
        }
        let labels = labelList(parameters)
        return FacadePlan(path: path, isNewFile: existing == nil, text: text, function: functionText,
                          candidateID: "\(path)#\(enumName).\(request.name)(\(labels))", enumName: enumName,
                          hasPlaceholder: functionText.contains(placeholderOpen), limits: limits, needsApp: needsApp, notes: notes,
                          pairedReadID: request.pairedRead.map { "\(path)#\(enumName).\($0)()" })
    }

    /// `(_:limit:)` labels of a parameter clause written as Swift.
    static func labelList(_ parameters: String) -> String {
        var depth = 0
        var parts: [String] = []
        var current = ""
        for character in parameters {
            if "([<{".contains(character) { depth += 1 }
            if ")]>}".contains(character) { depth -= 1 }
            if character == ",", depth == 0 { parts.append(current); current = "" } else { current.append(character) }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
        return parts.map { part in
            let head = part.split(separator: ":").first.map(String.init) ?? ""
            return (head.split(separator: " ").first.map(String.init) ?? "_") + ":"
        }.joined()
    }

    /// What a completion handler delivers and how to resume with it.
    static func callback(_ type: String) -> (value: String?, throwing: Bool, resume: String) {
        var inner = type
        for prefix in ["@escaping ", "@Sendable ", "@MainActor "] { inner = inner.replacingOccurrences(of: prefix, with: "") }
        guard let open = inner.firstIndex(of: "("), let arrow = inner.range(of: "->") else { return (nil, false, "continuation.resume()") }
        let arguments = inner[inner.index(after: open)..<arrow.lowerBound].trimmingCharacters(in: .whitespaces).dropLast()
        let text = String(arguments).trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return (nil, false, "continuation.resume()") }
        if text.hasPrefix("Result<"), let comma = text.firstIndex(of: ",") {
            return (String(text[text.index(text.startIndex, offsetBy: 7)..<comma]), true, "continuation.resume(with: $0)")
        }
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, parts[1].hasPrefix("Error") || parts[1].hasPrefix("(any Error)") || parts[1].hasPrefix("NSError") {
            let value = parts[0].hasSuffix("?") ? String(parts[0].dropLast()) : parts[0]
            return (value, true, "value, error in if let value { continuation.resume(returning: value) } else { continuation.resume(throwing: error ?? CancellationError()) }")
        }
        if parts.count == 1, parts[0].hasPrefix("Error") || parts[0].hasPrefix("(any Error)") {
            return (nil, true, "error in if let error { continuation.resume(throwing: error) } else { continuation.resume() }")
        }
        if parts.count == 1 { return (parts[0], false, "continuation.resume(returning: $0)") }
        return ("(\(text))", false, "continuation.resume(returning: ($0, $1))")
    }
}
