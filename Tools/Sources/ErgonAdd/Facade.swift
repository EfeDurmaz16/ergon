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

    public init(name: String, over: String? = nil, from: String? = nil, parameters: String? = nil, returns: String? = nil,
                isWrite: Bool = false, file: String? = nil, targetModule: String? = nil, pairedRead: String? = nil) {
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
        var notes: [String] = []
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
            parameters = "_ name: String"
            returns = "String"
            effects = " throws"
            doc = "Runs one of \(app)'s \(type) commands by name. \(request.name)Names lists the names."
            let names = surface.names ?? []
            if !names.isEmpty, names.joined(separator: "|").count <= 1500 {
                limits.append("name=" + names.joined(separator: "|"))
                notes.append("The argument is limited to the \(names.count) names in \(type), so a wrong name is refused before anyone is asked to approve it.")
            }
            let lookup = surface.lookup ?? "<#the \(type) named `name`#>"
            let run = surface.runner.map { "command.\($0)()" } ?? "<#run `command` the way the app does#>"
            body = ["guard let command = \(lookup) else { throw UnknownName(name: name) }", run, "return \"Asked \(app) to run \\(name).\""]
            extra = [
                "    /// The names \(request.name) accepts.",
                "    static func \(request.name)Names() -> [String] {",
                "        [" + names.map { "\"\($0)\"" }.joined(separator: ", ") + "]",
                "    }",
                "",
            ]
            needsApp = true
            notes.append("A command that is posted and handled later returns before anything happened. Say how a caller can check: pair it with a read and name that read in the doc comment.")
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
        } else if let source {
            doc = source.docComment?.text.split(separator: "\n").first.map(String.init) ?? doc
            let signature = source.signature
            var kept = signature.parameters
            var completion: Parameter?
            if let last = kept.last, last.type.contains("->"), last.type.hasSuffix("Void") || last.type.hasSuffix("()") {
                completion = last
                kept.removeLast()
            }
            parameters = request.parameters ?? kept.map { parameter in
                let label = parameter.label.map { $0 == parameter.name ? $0 : "\($0) \(parameter.name)" } ?? "_ \(parameter.name)"
                return "\(label): \(parameter.type)" + (parameter.defaultValue.map { " = \($0)" } ?? "")
            }.joined(separator: ", ")
            let arguments = kept.map { ($0.label.map { "\($0): " } ?? "") + $0.name }
            let owner = source.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
            let receiver = signature.isStatic ? owner : holder == nil ? "<#the \(owner) the app keeps#>" : "source"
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
                notes.append("The callback is wrapped in a continuation, so the tool call returns the value the callback delivers.")
            } else {
                returns = request.returns ?? signature.returnType.flatMap { $0 == "Void" || $0 == "()" ? nil : $0 }
                effects = (signature.isAsync ? " async" : "") + (signature.throwsKind != .none ? " throws" : "")
                let call = source.kind == .computedProperty ? target : "\(target)(\(arguments.joined(separator: ", ")))"
                body = [(returns == nil ? "" : "return ") + tryAwait + call]
            }
            for issue in source.binding.issues where issue.code != .needsReceiver && issue.code != .closureParameter {
                notes.append("Scan's reason still stands for the facade's own signature (\(issue.code.rawValue): \(issue.message)). Change the parameters or the return type to plain values.")
            }
        } else {
            body = ["<#Read what you need from `source` and return it.#>"]
            if returns == nil, !request.isWrite { returns = "<#Result#>" }
        }

        if let holder, body.joined().contains("source") || source == nil {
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
        if let existing {
            guard existing.text.contains("enum \(enumName)") else {
                throw AddError("\(existing.path) exists and does not declare `enum \(enumName)`. Pass --file to write somewhere else.")
            }
            guard !existing.text.contains("func \(request.name)(") else {
                throw AddError("\(enumName) already has a function named \(request.name). Pick another name or edit it in \(existing.path).")
            }
            guard let close = existing.text.lastIndex(of: "}") else { throw AddError("\(existing.path) has no closing brace to add before.") }
            text = String(existing.text[..<close]).trimmingCharacters(in: .newlines) + "\n\n" + functionText + "\n}\n"
        } else {
            var imports = ["Foundation"]
            for name in (anchor.flatMap { surfaces.imports[$0.0] } ?? []) where !imports.contains(name) && name != "SwiftUI" { imports.append(name) }
            if holder?.kind == .delegate, !imports.contains("AppKit") { imports.append("AppKit") }
            var lines = imports.sorted().map { "import \($0)" } + [""]
            lines.append("/// What an AI client may ask \(app). Each function is bound with `ergon add` and reaches an")
            lines.append("/// object the app already keeps, so it answers from the running app.")
            lines.append("\(access)enum \(enumName) {")
            lines.append("    /// The app has not finished starting.")
            lines.append("    struct NotReady: Error, CustomStringConvertible {")
            lines.append("        var description: String { \"\(app) is not ready yet. Try again in a moment.\" }")
            lines.append("    }")
            lines.append("")
            lines.append("    /// A name the app does not have.")
            lines.append("    struct UnknownName: Error, CustomStringConvertible {")
            lines.append("        var name: String")
            lines.append("        var description: String { \"\(app) has nothing named \\(name).\" }")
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
