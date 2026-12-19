import ErgonScan
import Foundation

/// A developer's mark in source: a comment line right above a declaration that says the
/// declaration should become a tool.
///
///     // @ErgonAction(.read)
///     func hoursLogged(on project: String) -> Double
///
///     // @ErgonAction(.write, name: "logWork", description: "Log time on a project")
///     func log(hours: Double, on project: String) throws
///
/// It is a comment, not a Swift macro, so the app needs no new dependency and compiles the same
/// with or without Ergon (docs/action-marker.md says why). `ergon add --marked` reads it.
/// The mark is the developer's decision, written by the developer; it is still only data here,
/// and nothing in it is run.
public struct Mark: Sendable, Equatable {
    public enum Effect: String, Sendable { case read, write }

    public var effect: Effect
    /// The tool name, when the developer chose one.
    public var name: String?
    public var description: String?
    /// `strong: true`: the write also asks for Touch ID or the password. As `ergon add --strong`.
    public var strong: Bool?
    /// `receiver: .current` or `.hook`: the live object the member runs on. As `--receiver`.
    public var receiver: String?
    /// `context: .selection`: the write is pinned to what the prompt showed. As `--context`.
    public var context: String?
    /// `acceptEffect: true` on a read: you read the function and the signs of a change that the
    /// scan found in it are safe. As `ergon add --read --accept-effect`.
    public var acceptEffect: Bool?
    /// `showChanges: true` on a live write: the prompt shows the lines that go and the lines that
    /// come. As `--show-changes`; `false` is `--no-show-changes`.
    public var showChanges: Bool?

    public init(
        effect: Effect, name: String? = nil, description: String? = nil, strong: Bool? = nil, receiver: String? = nil,
        context: String? = nil, acceptEffect: Bool? = nil, showChanges: Bool? = nil
    ) {
        self.showChanges = showChanges
        self.acceptEffect = acceptEffect
        self.effect = effect
        self.name = name
        self.description = description
        self.strong = strong
        self.receiver = receiver
        self.context = context
    }

    /// The text that starts a mark, after `//` and spaces.
    static let keyword = "@ErgonAction"

    public struct Failure: Error, Equatable, Sendable {
        public var message: String
    }

    /// Whether a source line is a mark, well formed or not. Doc comments (`///`) are not marks:
    /// they are prose that tools show to people.
    static func isMark(_ line: String) -> Bool { body(of: line) != nil }

    /// What follows `@ErgonAction` on a mark line, or nil when the line is not one.
    private static func body(of line: String) -> Substring? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        // `///` leaves a slash in front of the keyword, so a doc comment never matches.
        guard trimmed.hasPrefix("//") else { return nil }
        let comment = trimmed.dropFirst(2).drop(while: { $0 == " " || $0 == "\t" })
        guard comment.hasPrefix(keyword) else { return nil }
        let rest = comment.dropFirst(keyword.count)
        // `@ErgonActions` or `@ErgonActionFoo` is some other word.
        if let next = rest.first, next.isLetter || next.isNumber || next == "_" { return nil }
        return rest
    }

    /// Parses one mark line. The effect is required: nobody but the developer can say whether
    /// a function reads or writes.
    public static func parse(_ line: String) -> Result<Mark, Failure> {
        guard let body = body(of: line) else { return .failure(Failure(message: "not an @ErgonAction mark")) }
        var reader = Reader(text: Array(body))
        reader.skipSpaces()
        guard reader.take("(") else {
            return .failure(Failure(message: "say whether it reads or writes: @ErgonAction(.read) or @ErgonAction(.write)"))
        }
        var effect: Effect?
        var name: String?
        var description: String?
        var strong: Bool?
        var receiver: String?
        var context: String?
        var acceptEffect: Bool?
        var showChanges: Bool?
        while true {
            reader.skipSpaces()
            if reader.take(")") { break }
            let word = reader.word()
            reader.skipSpaces()
            switch word {
            case ".read", ".write":
                guard effect == nil else { return .failure(Failure(message: "the effect is given twice")) }
                effect = word == ".read" ? .read : .write
            case "name", "description":
                guard reader.take(":") else { return .failure(Failure(message: "\(word) needs a value: \(word): \"...\"")) }
                reader.skipSpaces()
                guard let value = reader.string() else {
                    return .failure(Failure(message: "\(word) must be a plain string in double quotes, without interpolation"))
                }
                if word == "name" {
                    guard name == nil else { return .failure(Failure(message: "name is given twice")) }
                    name = value
                } else {
                    guard description == nil else { return .failure(Failure(message: "description is given twice")) }
                    description = value
                }
            case "strong", "receiver", "context", "acceptEffect", "showChanges":
                guard reader.take(":") else { return .failure(Failure(message: "\(word) needs a value")) }
                reader.skipSpaces()
                let value = reader.word()
                switch (word, value) {
                case ("strong", "true") where strong == nil: strong = true
                case ("strong", "false") where strong == nil: strong = false
                case ("receiver", ".current") where receiver == nil: receiver = "current"
                case ("receiver", ".hook") where receiver == nil: receiver = "hook"
                case ("context", ".selection") where context == nil: context = "selection"
                case ("acceptEffect", "true") where acceptEffect == nil: acceptEffect = true
                case ("showChanges", "true") where showChanges == nil: showChanges = true
                case ("showChanges", "false") where showChanges == nil: showChanges = false
                default:
                    let allowed = ["strong": "true or false", "receiver": ".current or .hook", "context": ".selection", "acceptEffect": "true", "showChanges": "true or false"]
                    return .failure(Failure(message: "\(word) is given twice, or is not \(allowed[word] ?? "")"))
                }
            default:
                return .failure(Failure(message: "\"\(word.isEmpty ? String(reader.rest.prefix(12)) : word)\" is not understood. Use .read or .write, then name:, description:, strong:, receiver:, context:, showChanges: or acceptEffect: if you want them"))
            }
            reader.skipSpaces()
            if reader.take(",") { continue }
            guard reader.take(")") else { return .failure(Failure(message: "a comma or a closing parenthesis is missing")) }
            break
        }
        reader.skipSpaces()
        guard reader.rest.isEmpty else { return .failure(Failure(message: "nothing may follow the closing parenthesis")) }
        guard let effect else {
            return .failure(Failure(message: "say whether it reads or writes: @ErgonAction(.read) or @ErgonAction(.write)"))
        }
        if let name, name.isEmpty { return .failure(Failure(message: "name is empty")) }
        if effect == .read, strong != nil || context != nil || showChanges != nil {
            return .failure(Failure(message: "strong:, context: and showChanges: belong to a write. A read never asks"))
        }
        if effect == .write, acceptEffect != nil {
            return .failure(Failure(message: "acceptEffect: belongs to a read. A write always asks"))
        }
        return .success(
            Mark(
                effect: effect, name: name, description: description, strong: strong, receiver: receiver, context: context,
                acceptEffect: acceptEffect, showChanges: showChanges))
    }

    private struct Reader {
        var text: [Character]
        var index = 0

        var rest: String { String(text[index...]) }

        mutating func skipSpaces() {
            while index < text.count, text[index] == " " || text[index] == "\t" { index += 1 }
        }

        mutating func take(_ character: Character) -> Bool {
            guard index < text.count, text[index] == character else { return false }
            index += 1
            return true
        }

        /// Letters, digits, `_` and a leading dot.
        mutating func word() -> String {
            var out = ""
            if index < text.count, text[index] == "." {
                out.append(".")
                index += 1
            }
            while index < text.count, text[index].isLetter || text[index].isNumber || text[index] == "_" {
                out.append(text[index])
                index += 1
            }
            return out
        }

        /// A double-quoted string with `\"` and `\\` only. Interpolation and other escapes are
        /// refused, so the text is exactly what the developer sees.
        mutating func string() -> String? {
            guard take("\"") else { return nil }
            var out = ""
            while index < text.count {
                let character = text[index]
                index += 1
                switch character {
                case "\"": return out
                case "\\":
                    guard index < text.count, text[index] == "\"" || text[index] == "\\" else { return nil }
                    out.append(text[index])
                    index += 1
                default: out.append(character)
                }
            }
            return nil
        }
    }
}
