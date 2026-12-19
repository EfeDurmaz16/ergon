import ErgonScan
import Foundation

/// The parts of a facade function over a command server or a self-posted notification
/// (`MoreSurfaces` in ErgonScan finds them). `Facade.plan` puts the parts into the file.
struct FacadePieces {
    var parameters: String
    var returns: String?
    var effects: String
    var doc: String
    var body: [String]
    /// Lines that go before the function: a helper or an error type, written once per file.
    var extra: [String] = []
    var limits: [String] = []
    var notes: [String] = []
}

enum MoreFacades {
    /// `commands:Command/list-panes` names one command of a command server. Returns the surface id
    /// and the command.
    static func split(_ over: String?) -> (over: String?, command: String?) {
        guard let over, over.hasPrefix("commands:"), let slash = over.firstIndex(of: "/") else { return (over, nil) }
        return (String(over[..<slash]), String(over[over.index(after: slash)...]))
    }

    static func pieces(_ surface: Surface, request: FacadeRequest, command: String?, app: String, existing: String?) throws -> FacadePieces? {
        switch surface.kind {
        case .commandServer: return try commandServer(surface, request: request, command: command, app: app, existing: existing)
        case .postedNotification:
            // Posting makes the app's observer act, so it is never a read.
            guard request.isWrite else {
                throw AddError("Posting \(surface.id.dropFirst("notification:".count)) makes \(app) act on it, so it cannot be added as a read. Use --write, which asks for approval.")
            }
            return notification(surface, request: request, app: app)
        default: return nil
        }
    }

    // MARK: - One function per command

    private static func commandServer(_ surface: Surface, request: FacadeRequest, command: String?, app: String, existing: String?) throws -> FacadePieces {
        let names = surface.names ?? []
        // `--over commands:Command/list-panes`, or a function named for the command: listPanes.
        // The command may be followed by the words it takes, as the app's own client would type them:
        // `list-panes --json`, `workspace <name>`. `<name>` stands for the parameter `name`.
        let typed = command?.split(separator: " ").map(String.init) ?? []
        let form = typed.count > 1 ? Array(typed.dropFirst()) : nil
        let command = typed.first
        let wanted = command ?? names.first { camel($0) == request.name }
        guard let wanted, names.contains(wanted) else {
            let list = names.prefix(12).joined(separator: ", ") + (names.count > 12 ? ", and \(names.count - 12) more" : "")
            throw AddError((command.map { "\(surface.id) has no command named \($0)." } ?? "Say which command \(request.name) runs: --over \(surface.id)/<command>.")
                + " The commands: \(list).")
        }
        // A command may change the app. It is a read only where the command's own code shows it changes nothing.
        if !request.isWrite, !(surface.readOnlyNames ?? []).contains(wanted) {
            throw AddError("`\(wanted)` cannot be added as a read: its code calls into the app, so it may change something. Use --write, which asks for approval. Commands that only read: \((surface.readOnlyNames ?? []).isEmpty ? "none that scan could prove" : (surface.readOnlyNames ?? []).joined(separator: ", ")).")
        }
        let parser = surface.lookup ?? "the app's parser"
        let proto = surface.type ?? "command"
        // Each parameter becomes `--name value`, which is how most command lines take options.
        let parameters = request.parameters ?? ""
        var words = ["\"\(wanted)\""]
        if let form {
            let known = parameterNames(parameters)
            for word in form {
                guard word.hasPrefix("<"), word.hasSuffix(">") else { words.append("\"\(word)\""); continue }
                let name = String(word.dropFirst().dropLast())
                guard known.contains(name) else {
                    throw AddError("\(word) in the command's words is not a parameter. Name it in --params, for example --params '\(name): String'.")
                }
                words.append("String(describing: \(name))")
            }
            if let unused = known.first(where: { !form.contains("<\($0)>") }) {
                throw AddError("The parameter \(unused) is not in the command's words. Put <\(unused)> where `\(wanted)` takes it.")
            }
        } else {
            for name in parameterNames(parameters) { words += ["\"--\(kebab(name))\"", "String(describing: \(name))"] }
        }
        var pieces = FacadePieces(
            parameters: parameters, returns: "String", effects: " async throws",
            doc: "Runs \(app)'s `\(wanted)` command in the running app, the way its command line client does. <#What it returns or changes, and when an AI client should call it.#>",
            body: ["try await runCommand([\(words.joined(separator: ", "))])"])
        if existing?.contains("func runCommand(") != true {
            pieces.extra = [
                "    /// What a command said when it failed.",
                "    struct CommandFailed: LocalizedError {",
                "        var errorDescription: String?",
                "    }",
                "",
                "    /// Parses the words and runs the command in this process, the way the app's command server does.",
                "    @MainActor private static func runCommand(_ words: [String]) async throws -> String {",
                "        <#Parse `words` with \(parser), run the \(proto) it gives, return what it printed, and throw CommandFailed with its error text when it fails.#>",
                "    }",
                "",
            ]
            pieces.notes.append("runCommand is written once and every command function calls it. It is the only spot left to fill: \(parser) and \(proto).run are the app's own.")
        }
        if form == nil, !parameterNames(parameters).isEmpty {
            pieces.notes.append("Each parameter is passed as `--name value`. If `\(wanted)` takes it another way, say how: --over '\(surface.id)/\(wanted) <\(parameterNames(parameters)[0])>'.")
        }
        pieces.notes.append("One function per command keeps every approval readable. Do not add one function that takes a whole command line.")
        if request.isWrite {
            pieces.notes.append("Pair it with a read that shows the result, and name that read in the doc comment.")
        }
        return pieces
    }

    // MARK: - Posting what the app posts to itself

    private static func notification(_ surface: Surface, request: FacadeRequest, app: String) -> FacadePieces {
        let name = surface.type ?? "<#the notification name#>"
        let keys = surface.names ?? []
        let types = (surface.lookup ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        var notes: [String] = []
        var parameters = request.parameters ?? ""
        var post: String
        if !keys.isEmpty {
            if request.parameters == nil {
                parameters = keys.enumerated().map { index, key in
                    let type = index < types.count && types[index] != "?" ? types[index] : "<#type of \(key)#>"
                    return "\(key): \(type)"
                }.joined(separator: ", ")
            }
            let passed = Set(parameterNames(parameters))
            let info = keys.map { "\"\($0)\": \(passed.contains($0) ? $0 : "<#\($0)#>")" }.joined(separator: ", ")
            post = "NotificationCenter.default.post(name: \(name), object: nil, userInfo: [\(info)])"
            notes.append("The keys and their types are the ones the app's own observers read.")
        } else if let object = surface.runner {
            post = "NotificationCenter.default.post(name: \(name), object: <#the \(object) to send#>)"
            notes.append("The app sends a \(object) with it. Build one from plain parameters; a client cannot send an object.")
        } else {
            post = "NotificationCenter.default.post(name: \(name), object: nil)"
        }
        notes.append("Posting returns before anything happened. Pair it with a read that shows the result, and name that read in the doc comment.")
        notes.append("A value the observer ignores is ignored silently. Check names against what the app has before posting, and throw a LocalizedError for one it does not have.")
        let label = name.split(separator: ".").last.map(String.init) ?? "it"
        return FacadePieces(
            parameters: parameters, returns: "String", effects: "",
            doc: "<#What this changes, when an AI client should call it, and which read shows the result.#>",
            body: [post, "return \"Asked \(app) to handle \(label).\""], notes: notes)
    }

    // MARK: - Helpers

    /// `list-panes` to `listPanes`.
    static func camel(_ kebab: String) -> String {
        let parts = kebab.split(separator: "-")
        return (parts.first.map(String.init) ?? "") + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    /// `paneId` to `pane-id`.
    static func kebab(_ name: String) -> String {
        name.reduce(into: "") { out, character in
            if character.isUppercase, !out.isEmpty { out.append("-") }
            out.append(contentsOf: character.lowercased())
        }
    }

    /// The inner names of a parameter clause written as Swift: `id`, `limit`.
    static func parameterNames(_ parameters: String) -> [String] {
        var depth = 0
        var parts: [String] = []
        var current = ""
        for character in parameters {
            if "([<{".contains(character) { depth += 1 }
            if ")]>}".contains(character) { depth -= 1 }
            if character == ",", depth == 0 { parts.append(current); current = "" } else { current.append(character) }
        }
        parts.append(current)
        return parts.compactMap { part in
            part.split(separator: ":").first?.split(separator: " ").last.map(String.init)
        }.filter { !$0.isEmpty && $0 != "_" }
    }
}
