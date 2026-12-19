import Foundation

/// Two more things an app already answers from outside, found by reading source text:
///
/// - A command server: a protocol with `run(...)`, at least three types that conform to it, and a
///   parser that turns words into one of them. Listed as `commands:<Protocol>`, one name per type.
/// - A notification the app posts to itself and observes. Listed as `notification:<name>` with the
///   keys of its user info.
///
/// `Surface` keeps its fields; they are used like this.
///
/// | Field    | Command server                  | Notification                                   |
/// |----------|---------------------------------|------------------------------------------------|
/// | `names`  | the subcommand names            | the user info keys                             |
/// | `type`   | the protocol                    | the expression that names it, `.toggleModule`  |
/// | `lookup` | the parser function             | the key types in order, `String,Bool`, `?` unknown |
/// | `runner` | `run`                           | the type of the posted object, if there is one |
enum MoreSurfaces {
    static func detect(_ sources: [SourceFile], module: (String) -> String?) -> [Surface] {
        let files = sources.map { SourceFile(path: $0.path, text: withoutLineComments($0.text)) }
        return commandServers(files, module: module) + notifications(files, module: module)
    }

    // MARK: - Command servers

    static func commandServers(_ files: [SourceFile], module: (String) -> String?) -> [Surface] {
        var surfaces: [Surface] = []
        var conformers: [String: [String]] = [:]
        for file in files {
            for match in matches(#"(?m)^[ \t]*(?:(?:public|internal|private|fileprivate|package|final|indirect)\s+|@\w+(?:\([^)]*\))?\s+)*(?:struct|class|actor|enum)\s+(\w+)[^\n{:]*:\s*([^{\n]+)\{"#, in: file.text) {
                for parent in match[2].split(separator: ",") {
                    let name = parent.trimmingCharacters(in: .whitespaces).split(separator: "<").first.map(String.init) ?? ""
                    conformers[name, default: []].append(match[1])
                }
            }
        }
        for file in files {
            for found in ranges(#"(?m)^[ \t]*(?:(?:public|internal|package)\s+)?protocol\s+(\w+)[^{\n]*\{"#, in: file.text) {
                let name = found.groups[1]
                let types = conformers[name] ?? []
                guard types.count >= 3, let body = balanced(file.text, from: file.text.index(before: found.range.upperBound), open: "{", close: "}"),
                      body.range(of: #"func\s+run\s*\("#, options: .regularExpression) != nil else { continue }
                guard let parser = parser(for: name, types: types, in: files) else { continue }
                var names: [String] = []
                var readOnly: [String] = []
                for type in types {
                    let name = parser.names[type] ?? kebab(type)
                    if !names.contains(name) { names.append(name) }
                    if onlyReads(type: type, in: files), !readOnly.contains(name) { readOnly.append(name) }
                }
                surfaces.append(Surface(
                    id: "commands:\(name)", kind: .commandServer,
                    what: "\(names.count) commands behind \(parser.name), each a type with run(...): one facade function per command",
                    file: file.path, line: line(of: found.range.lowerBound, in: file.text), module: module(file.path), names: names,
                    type: name, lookup: parser.name, runner: "run", readOnlyNames: readOnly))
            }
        }
        return surfaces
    }

    /// Whether the code of a command type can be seen to change nothing: no assignment except to
    /// its own locals, and no call other than initialisers and a short list of pure members. A
    /// command that calls anything else may write, so it is not offered as a read.
    static func onlyReads(type: String, in files: [SourceFile]) -> Bool {
        let pure: Set<String> = ["run", "map", "compactMap", "flatMap", "filter", "sorted", "joined", "contains", "prefix", "suffix",
                                 "first", "last", "min", "max", "reduce", "encode", "dropFirst", "dropLast", "enumerated", "zip",
                                 "split", "components", "hasPrefix", "hasSuffix", "lowercased", "uppercased", "trimmingCharacters"]
        let keywords: Set<String> = ["if", "guard", "switch", "while", "for", "return", "catch", "func", "init", "case", "in", "try", "await"]
        var seen = false
        for file in files {
            let text = withoutLineComments(file.text)
            for found in ranges("(?m)^[ \\t]*(?:\\w+\\s+)*(?:struct|class|actor|enum|extension)\\s+\(type)\\b[^{\\n]*\\{", in: text) {
                guard let whole = balanced(text, from: text.index(before: found.range.upperBound), open: "{", close: "}") else { return false }
                seen = true
                // Words in string literals are not code.
                let body = whole.replacingOccurrences(of: #""(?:[^"\\\\\n]|\\\\.)*""#, with: "\"\"", options: .regularExpression)
                let locals = Set(matches(#"\b(?:let|var)\s+(\w+)"#, in: body).map { $0[1] })
                let declared = body.replacingOccurrences(of: #"\b(?:let|var)\s+\w+(?:\s*:\s*[^=\n{]+)?\s*="#, with: "", options: .regularExpression)
                for assigned in matches(#"([A-Za-z_]\w*)[\w.\[\]!?]*\s*(?:[-+*/%]|&&|\|\|)?=(?!=)"#, in: declared.replacingOccurrences(of: #"[=!<>]="#, with: " ", options: .regularExpression)) where !locals.contains(assigned[1]) {
                    return false
                }
                for call in matches(#"\b([a-z_]\w*)\s*\("#, in: body) where !pure.contains(call[1]) && !keywords.contains(call[1]) { return false }
            }
        }
        return seen
    }

    /// The function that turns words into a command: named `parse...`, and its text names the
    /// protocol or two of its types. Also the word each type answers to, where the body says so.
    private static func parser(for proto: String, types: [String], in files: [SourceFile]) -> (name: String, names: [String: String])? {
        var best: (name: String, names: [String: String], score: Int)?
        for file in files {
            for found in ranges(#"func\s+(parse\w*)\s*\("#, in: file.text) {
                guard let open = file.text[found.range.upperBound...].firstIndex(of: "{"),
                      !file.text[found.range.upperBound..<open].contains("\n\n"),
                      let body = balanced(file.text, from: open, open: "{", close: "}") else { continue }
                let signature = String(file.text[found.range.lowerBound..<open])
                let named = types.filter { body.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
                let mentionsProtocol = (signature + body).range(of: "\\b\(proto)\\b", options: .regularExpression) != nil
                guard named.count >= 2 || mentionsProtocol else { continue }
                var words: [String: String] = [:]
                // `case "workspace":` and, on that line or the ones under it, the type it makes.
                var word: String?
                for line in body.split(separator: "\n") {
                    if line.range(of: #"^\s*(case\s|default\s*:)"#, options: .regularExpression) != nil {
                        word = matches(#"case\s+"([^"]+)""#, in: String(line)).first?[1]
                    }
                    guard let word else { continue }
                    for type in named where words[type] == nil && line.range(of: "\\b\(type)\\b", options: .regularExpression) != nil { words[type] = word }
                }
                // `parseCommand` over `parseConfig`: the one named for the protocol wins.
                let isNamedForIt = found.groups[1].lowercased().contains(proto.lowercased())
                let score = (isNamedForIt ? 1000 : 0) + named.count * 2 + (mentionsProtocol ? 1 : 0)
                if best == nil || score > best!.score { best = (found.groups[1], words, score) }
            }
        }
        return best.map { ($0.name, $0.names) }
    }

    /// `ListWindowsCommand` to `list-windows`.
    static func kebab(_ type: String) -> String {
        var name = type
        for suffix in ["Command", "Cmd"] where name.hasSuffix(suffix) && name.count > suffix.count { name.removeLast(suffix.count) }
        var out = ""
        for character in name {
            if character.isUppercase, !out.isEmpty { out.append("-") }
            out.append(contentsOf: character.lowercased())
        }
        return out
    }

    // MARK: - Notifications

    private struct Posted {
        var expression: String
        var keys: [String] = []
        var object: String?
        var file: String
        var line: Int
        var posts = 0
        var observers = 0
    }

    static func notifications(_ files: [SourceFile], module: (String) -> String?) -> [Surface] {
        // Names the app declares itself. A system notification is never one of these.
        var declared: [String: String] = [:]
        for file in files {
            for found in ranges(#"static\s+let\s+(\w+)\s*(?::\s*[\w.]+)?\s*=\s*(?:NS)?Notification\.Name\("#, in: file.text) {
                let owner = enclosingType(before: found.range.lowerBound, in: file.text)
                let isNameExtension = owner == nil || owner == "Notification.Name" || owner == "NSNotification.Name"
                declared[found.groups[1]] = isNameExtension ? ".\(found.groups[1])" : "\(owner!).\(found.groups[1])"
            }
        }
        guard !declared.isEmpty else { return [] }

        var found: [String: Posted] = [:]
        var types: [String: String] = [:]
        for file in files {
            for call in calls("NotificationCenter.default.post(", in: file.text) {
                let arguments = labelled(call.arguments)
                guard let key = arguments["name"].flatMap(lastName), let expression = declared[key] else { continue }
                var entry = found[key] ?? Posted(expression: expression, file: file.path, line: line(of: call.start, in: file.text))
                entry.posts += 1
                if let info = arguments["userInfo"] {
                    for key in matches(#""([A-Za-z_]\w*)"\s*:"#, in: info).map({ $0[1] }) where !entry.keys.contains(key) { entry.keys.append(key) }
                }
                if let object = arguments["object"], object != "nil", object != "self",
                   let type = matches(#"^([A-Z][\w.]*)\s*\("#, in: object).first?[1] {
                    entry.object = type
                }
                found[key] = entry
            }
            for pattern in ["addObserver(", ".publisher(for:", ".notifications(named:"] {
                for call in calls(pattern, in: file.text) {
                    let arguments = labelled(call.arguments)
                    let named = arguments["forName"] ?? arguments["name"] ?? (pattern == "addObserver(" ? nil : call.arguments.split(separator: ",").first.map(String.init))
                    guard let key = named.flatMap(lastName), found[key] != nil || declared[key] != nil else { continue }
                    var entry = found[key] ?? Posted(expression: declared[key]!, file: file.path, line: line(of: call.start, in: file.text))
                    entry.observers += 1
                    found[key] = entry
                }
            }
            for match in matches(#"\[\s*"([A-Za-z_]\w*)"\s*\]\s*as[?!]\s*(\[?[A-Z][\w.]*(?:\s*:\s*[A-Z][\w.]*)?\]?)"#, in: file.text) where types[match[1]] == nil {
                types[match[1]] = match[2]
            }
        }
        // `unreadCountDidChange` reports something that happened. It is not a request, so it is left out.
        func isEvent(_ name: String) -> Bool {
            name.range(of: #"(Did|Will)[A-Z]|[Cc]hanged$|^did|^will"#, options: .regularExpression) != nil
        }
        return found.filter { $0.value.posts > 0 && $0.value.observers > 0 && !isEvent($0.key) }.sorted { $0.key < $1.key }.map { key, entry in
            let carries = !entry.keys.isEmpty ? "posted with " + entry.keys.joined(separator: ", ")
                : entry.object.map { "posted with a \($0) object" } ?? "posted with nothing"
            return Surface(
                id: "notification:\(key)", kind: .postedNotification,
                what: "Notification the app posts to itself, \(carries); handled in \(entry.observers) place\(entry.observers == 1 ? "" : "s")",
                file: entry.file, line: entry.line, module: module(entry.file), names: entry.keys,
                type: entry.expression, lookup: entry.keys.map { types[$0] ?? "?" }.joined(separator: ","), runner: entry.object)
        }
    }

    /// `.toggleModule`, `Self.requested`, `NSNotification.Name.toggleModule` all name `toggleModule`.
    private static func lastName(_ expression: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^[\w.]*\.?\w+$"#, options: .regularExpression) != nil else { return nil }
        return trimmed.split(separator: ".").last.map(String.init)
    }

    /// The type or extension a position sits in: the last declaration before it that starts a line
    /// with less indentation.
    private static func enclosingType(before index: String.Index, in text: String) -> String? {
        let lines = text[..<index].split(separator: "\n", omittingEmptySubsequences: false)
        guard let own = lines.last else { return nil }
        let indent = own.prefix { $0 == " " || $0 == "\t" }.count
        for line in lines.dropLast().reversed() {
            guard line.prefix(while: { $0 == " " || $0 == "\t" }).count < indent || indent == 0 else { continue }
            if let match = matches(#"^[ \t]*(?:(?:public|internal|private|fileprivate|package|final)\s+|@\w+\s+)*(?:extension|enum|struct|class|actor)\s+([\w.]+)"#, in: String(line)).first {
                return match[1]
            }
            if indent == 0 { return nil }
        }
        return nil
    }

    // MARK: - Text helpers

    /// Drops `//` comments so commented-out code is not read as code. String contents are kept.
    static func withoutLineComments(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            var inString = false
            var previous: Character = " "
            for index in line.indices {
                let character = line[index]
                if character == "\"", previous != "\\" { inString.toggle() }
                if character == "/", previous == "/", !inString { return line[..<line.index(before: index)] }
                previous = character
            }
            return line
        }.joined(separator: "\n")
    }

    static func matches(_ pattern: String, in text: String) -> [[String]] { ranges(pattern, in: text).map(\.groups) }

    static func ranges(_ pattern: String, in text: String) -> [(range: Range<String.Index>, groups: [String])] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            return (range, groups)
        }
    }

    /// The text between the bracket at `from` and the one that closes it.
    static func balanced(_ text: String, from: String.Index, open: Character, close: Character) -> String? {
        guard from < text.endIndex, text[from] == open else { return nil }
        var depth = 0
        var index = from
        while index < text.endIndex {
            if text[index] == open { depth += 1 }
            if text[index] == close {
                depth -= 1
                if depth == 0 { return String(text[text.index(after: from)..<index]) }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Every call that starts with `prefix`, which ends in `(` or in a first label.
    private static func calls(_ prefix: String, in text: String) -> [(start: String.Index, arguments: String)] {
        var out: [(String.Index, String)] = []
        var search = text.startIndex
        guard let paren = prefix.lastIndex(of: "(") else { return [] }
        let head = String(prefix[...paren])
        let label = String(prefix[prefix.index(after: paren)...])
        while let found = text.range(of: head, range: search..<text.endIndex) {
            search = found.upperBound
            guard let inside = balanced(text, from: text.index(before: found.upperBound), open: "(", close: ")") else { continue }
            let trimmed = inside.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty { out.append((found.lowerBound, trimmed)) } else if trimmed.hasPrefix(label) {
                out.append((found.lowerBound, String(trimmed.dropFirst(label.count))))
            }
        }
        return out
    }

    /// `name: .x, object: nil, userInfo: [...]` as label to text, split at top-level commas.
    private static func labelled(_ arguments: String) -> [String: String] {
        var parts: [String] = []
        var depth = 0
        var current = ""
        for character in arguments {
            if "([{".contains(character) { depth += 1 }
            if ")]}".contains(character) { depth -= 1 }
            if character == ",", depth == 0 { parts.append(current); current = "" } else { current.append(character) }
        }
        parts.append(current)
        var out: [String: String] = [:]
        for part in parts {
            guard let colon = part.firstIndex(of: ":") else { continue }
            let label = part[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.range(of: #"^\w+$"#, options: .regularExpression) != nil else { continue }
            out[label] = part[part.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private static func line(of index: String.Index, in text: String) -> Int {
        text[..<index].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }
}
