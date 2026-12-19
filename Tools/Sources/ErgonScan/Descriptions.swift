import Foundation

/// The words a tool and its inputs would be published with, read from the source: an App
/// Intent's description, title, parameter titles and summary, or a member's doc comment and
/// argument labels. `ergon add` uses the same text, so what scan judges is what a model sees.
public struct ToolText: Codable, Sendable, Equatable {
    /// The tool description, nil when the source gives nothing to make one from.
    public var description: String?
    /// A note per input, keyed by input name. Inputs the source says nothing about are absent.
    public var parameters: [String: String]
    /// Why the description is too thin for a model to choose the tool by, nil when it is not.
    public var thin: String?
}

public enum Descriptions {
    /// What to do about a thin description, printed under the reason.
    public static let fix = "add a /// comment that says what it returns and when to call it, or pass --describe to ergon add"

    public static func text(for candidate: Candidate) -> ToolText {
        var notes: [String: String] = [:]
        var description: String?
        if let intent = candidate.appIntent {
            description = clean(intent.description) ?? clean(intent.title)
            // The summary is the sentence Shortcuts shows; it ties the inputs to the action.
            if clean(intent.description) == nil, let summary = intent.summary, let title = description {
                let shown = summary.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
                if shown.caseInsensitiveCompare(title) != .orderedSame { description = sentence(title) + " " + sentence(shown) }
            }
            for parameter in intent.parameters {
                var parts: [String] = []
                if let title = clean(parameter.title), !sameWords(title, parameter.name) { parts.append(title) }
                if let text = clean(parameter.description) { parts.append(text) }
                if parameter.optionsProvider != nil { parts.append("One of the values the app offers") }
                if let value = literalDefault(parameter.defaultValue) { parts.append("Default: \(value)") }
                if !parts.isEmpty { notes[parameter.name] = parts.map(sentence).joined(separator: " ") }
            }
        } else {
            let doc = DocComment(candidate.docComment?.text ?? "")
            description = doc.summary
            if let returns = doc.returns, let summary = description {
                description = sentence(summary) + " Returns " + sentence(lowercasedFirst(returns))
            }
            for parameter in candidate.signature.parameters {
                var parts: [String] = []
                if let text = doc.parameters[parameter.name] {
                    parts.append(text)
                } else if let label = parameter.label, label != parameter.name {
                    // A Swift call reads as a phrase, `host(of: url)` as "host of url", and the
                    // phrase says what the argument is to the function.
                    parts.append((words(candidate.signature.name) + words(label) + words(parameter.name)).joined(separator: " "))
                }
                if let value = literalDefault(parameter.defaultValue) { parts.append("Default: \(value)") }
                if !parts.isEmpty { notes[parameter.name] = parts.map(sentence).joined(separator: " ") }
            }
        }
        // The one place every description and input note leaves from: nothing a reader cannot see
        // goes on to ergon.json or a client's tool list.
        description = description.map { shortened(visible($0), to: 300) }
        notes = notes.mapValues(visible).filter { !$0.value.isEmpty }
        return ToolText(description: description, parameters: notes, thin: thin(description, candidate))
    }

    /// Sets `thinDescription` on a bindable candidate whose description would not tell a model
    /// when to call it.
    static func attach(to candidate: inout Candidate) {
        guard candidate.binding.status == .bindable else { return }
        candidate.thinDescription = text(for: candidate).thin
    }

    private static func thin(_ description: String?, _ candidate: Candidate) -> String? {
        let name = candidate.signature.name
        guard let description else {
            let source = candidate.kind == .appIntent ? "no title or description" : "no doc comment"
            return "\(source): a model would see only the name `\(name)`"
        }
        let count = description.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
        if count < 3 { return "the description is \(count == 1 ? "one word" : "\(count) words") (\"\(description.prefix(60))\"), which does not say when to call it" }
        return nil
    }

    // MARK: Proposal

    /// A description for a candidate whose own would be thin, made only of what the
    /// declaration shows: the call read as a phrase, the type it belongs to, what it takes and
    /// what it returns, and the first sentence of the owning type's doc comment. It says
    /// nothing about what the code does beyond that.
    public static func proposal(for candidate: Candidate, ownerDoc: String? = nil) -> String {
        let path = candidate.qualifiedName.split(separator: ".").map(String.init)
        let owner = candidate.kind == .appIntent ? nil : path.dropLast().last
        let ownerWords = owner.map { words($0).joined(separator: " ") }
        var sentences: [String] = []

        // What the source already says, however short, comes first.
        let own = text(for: candidate).description
        if let own {
            sentences.append(sentence(own))
        } else if candidate.kind == .computedProperty, let ownerWords {
            sentences.append(sentence(capitalized("\(ownerWords)'s " + words(candidate.signature.name).joined(separator: " "))))
        } else {
            var phrase = words(candidate.signature.name)
            for parameter in candidate.signature.parameters where !candidate.binding.omittedParameters.contains(parameter.name) {
                if let label = parameter.label, label != parameter.name { phrase += words(label) }
                phrase += words(parameter.name)
            }
            let call = phrase.joined(separator: " ")
            sentences.append(sentence(capitalized(ownerWords.map { "\(call), on \($0)" } ?? call)))
        }

        let inputs = candidate.binding.inputs.filter { $0.name != "self" }
        if !inputs.isEmpty {
            let listed = inputs.map { input in
                "\(input.name) (\(typeWords(input.type))\(input.required ? "" : ", optional"))"
            }
            sentences.append("Takes " + listed.joined(separator: ", ") + ".")
        }
        if let output = candidate.binding.output {
            sentences.append(output == .void ? "Returns nothing." : "Returns \(typeWords(output)).")
        }
        if let ownerDoc, let owner, let first = DocComment(ownerDoc).summary {
            let line = first.split(separator: ". ").first.map(String.init) ?? first
            sentences.append("\(owner): " + sentence(String(line.prefix(120))))
        }
        return shortened(visible(sentences.joined(separator: " ")), to: 300)
    }

    /// `text` without characters that draw nothing: Unicode tag characters, direction overrides,
    /// zero width marks, controls, private use. A model reads them and a developer cannot.
    /// What to tell the author when a candidate throws errors whose text a client never sees.
    public static func silentErrorNote(_ candidate: Candidate) -> String? {
        guard let names = candidate.silentErrors, !names.isEmpty else { return nil }
        let list = names.joined(separator: ", ")
        return "throws \(list), which \(names.count == 1 ? "is" : "are") not LocalizedError, so a client sees a general failure and not your message. "
            + "fix: add `extension \(names[0]): LocalizedError { var errorDescription: String? { ... } }`, or throw a ToolRefusal."
    }

    public static func visible(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format, .control, .privateUse, .surrogate, .unassigned: continue
            case .lineSeparator, .paragraphSeparator: scalars.append(" ")
            default:
                // Variation selectors and the tag block's base are marks that draw nothing alone.
                if (0xFE00...0xFE0F).contains(scalar.value) || (0xE0000...0xE0FFF).contains(scalar.value) { continue }
                scalars.append(scalar)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// `text` cut to `limit` characters at the end of a sentence, or else at the end of a word.
    static func shortened(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        let characters = Array(head)
        // The last sentence end that keeps at least a third of the room.
        var index = characters.count - 1
        while index >= limit / 3 {
            if ".!?".contains(characters[index]), index + 1 == characters.count || characters[index + 1] == " " {
                return String(characters[...index])
            }
            index -= 1
        }
        guard let space = head.lastIndex(of: " ") else { return head }
        return head[..<space].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "..."
    }

    /// True when a string default should not be published: it reads as a credential, not as a
    /// value a caller would type.
    public static func looksSecret(_ value: String) -> Bool {
        let lower = value.lowercased()
        let marks = ["sk-", "sk_", "pk_", "rk_", "ghp_", "gho_", "ghs_", "github_pat_", "xoxb-", "xoxp-", "akia", "aiza",
                     "bearer ", "basic ", "token", "secret", "password", "passwd", "apikey", "api_key", "api-key", "-----begin", "eyj"]
        if marks.contains(where: lower.contains) { return true }
        // A long run with no spaces that mixes letters and digits: a key, a hash or an id.
        if value.count >= 16, !value.contains(" "), value.contains(where: \.isNumber), value.contains(where: \.isLetter) { return true }
        // An address with a user part, as in https://name:pass@host.
        if lower.contains("://"), lower.contains("@") { return true }
        return false
    }

    /// A JSON-facing type in words a model reads as a value, not as Swift.
    public static func typeWords(_ type: ErgonType) -> String {
        switch type {
        case .string(swift: "Data", format: _): return "bytes as base64"
        case let .string(_, format):
            switch format {
            case "date-time": return "a date and time"
            case "uri": return "a URL"
            case "uuid": return "a UUID"
            default: return "text"
            }
        case .boolean: return "true or false"
        case .integer: return "a whole number"
        case .number: return "a number"
        case let .array(items): return "a list of " + plural(items)
        case let .map(values): return "named " + plural(values)
        case let .optional(wrapped): return typeWords(wrapped) + " or nothing"
        case let .enumeration(name, _, cases):
            return cases.count <= 6 && !cases.isEmpty ? "one of " + cases.map(\.rawValue).joined(separator: ", ") : "a \(name) value"
        case let .object(name, _): return "a \(name)"
        case let .entity(name, _): return "a \(name)"
        case let .reference(name): return "a \(name)"
        case .void: return "nothing"
        }
    }

    private static func plural(_ type: ErgonType) -> String {
        switch type {
        case .string(swift: "Data", format: _): return "base64 byte strings"
        case let .string(_, format): return format == "date-time" ? "dates" : format == "uri" ? "URLs" : format == "uuid" ? "UUIDs" : "texts"
        case .boolean: return "true or false values"
        case .integer: return "whole numbers"
        case .number: return "numbers"
        case let .object(name, _), let .entity(name, _), let .reference(name), let .enumeration(name, _, _): return "\(name) items"
        default: return "items"
        }
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// Sets `proposedDescription` on a candidate already marked thin.
    static func propose(for candidate: inout Candidate, ownerDoc: String?) {
        guard candidate.thinDescription != nil else { return }
        candidate.proposedDescription = proposal(for: candidate, ownerDoc: ownerDoc)
    }

    // MARK: Text

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        // A value that is not a string literal is kept by scan as source text; that is not prose.
        if line.isEmpty || line.contains("(") && line.hasSuffix(")") && !line.contains(" ") { return nil }
        return line
    }

    private static func sentence(_ text: String) -> String {
        guard let last = text.last else { return text }
        return ".!?".contains(last) ? text : text + "."
    }

    private static func lowercasedFirst(_ text: String) -> String {
        // "The total" becomes "the total"; "URL of the file" stays.
        let first = text.prefix { !$0.isWhitespace }
        if first.dropFirst().contains(where: \.isUppercase) { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// `upTo` as `["up", "to"]`.
    static func words(_ identifier: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in identifier {
            if character == "_" { if !current.isEmpty { words.append(current); current = "" }; continue }
            if character.isUppercase, let last = current.last, !last.isUppercase, !current.isEmpty { words.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.lowercased() }
    }

    private static func sameWords(_ title: String, _ name: String) -> Bool {
        title.lowercased().filter { $0.isLetter || $0.isNumber } == name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// A default worth telling a model: a number, a Boolean, a short string or an enum case.
    private static func literalDefault(_ value: String?) -> String? {
        guard let value, value != "nil", value.count <= 40 else { return nil }
        if value == "true" || value == "false" || Double(value.replacingOccurrences(of: "_", with: "")) != nil { return value }
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2, !value.contains("\\") {
            let inner = String(value.dropFirst().dropLast())
            if inner.isEmpty || inner.contains("\"") || looksSecret(inner) { return nil }
            return inner
        }
        if value.hasPrefix("."), value.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), value.count > 1 {
            return String(value.dropFirst())
        }
        return nil
    }
}

/// The parts of a doc comment a tool description is made from.
struct DocComment {
    /// The first paragraph, without the `- Parameter` style fields.
    var summary: String?
    var returns: String?
    var parameters: [String: String] = [:]

    init(_ text: String) {
        var prose: [String] = []
        var field: (name: String?, text: String)?
        var inParameters = false
        var sawBlank = false
        func close(_ field: (name: String?, text: String)?, into doc: inout DocComment) {
            guard let field else { return }
            let text = field.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            if let name = field.name { doc.parameters[name] = text } else { doc.returns = text }
        }
        for raw in text.components(separatedBy: "\n") {
            let indented = raw.hasPrefix("  ") || raw.hasPrefix("\t")
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else {
                if line.isEmpty {
                    close(field, into: &self); field = nil
                    if !prose.isEmpty { sawBlank = true }
                } else if field != nil {
                    field!.text += " " + line
                } else if !sawBlank, !inParameters {
                    prose.append(line)
                }
                continue
            }
            close(field, into: &self); field = nil
            let item = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            let lower = item.lowercased()
            if lower.hasPrefix("parameters:") { inParameters = true; continue }
            if lower.hasPrefix("parameter ") {
                inParameters = false
                let rest = item.dropFirst("parameter ".count)
                if let colon = rest.firstIndex(of: ":") {
                    field = (String(rest[..<colon]).trimmingCharacters(in: .whitespaces), String(rest[rest.index(after: colon)...]))
                }
            } else if lower.hasPrefix("returns:") {
                inParameters = false
                field = (nil, String(item.dropFirst("returns:".count)))
            } else if inParameters, indented, let colon = item.firstIndex(of: ":") {
                field = (String(item[..<colon]).trimmingCharacters(in: .whitespaces), String(item[item.index(after: colon)...]))
            } else {
                // `- Throws:`, `- Note:` and the like end the parameter list and are not used.
                inParameters = false
                if prose.isEmpty { sawBlank = true }
            }
        }
        close(field, into: &self)
        let joined = prose.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        summary = joined.isEmpty ? nil : joined
    }
}
