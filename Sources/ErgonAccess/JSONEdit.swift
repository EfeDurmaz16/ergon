import Foundation

/// Edits one entry under `mcpServers` in a client's JSON config as text, so every other byte of
/// the user's file (key order, spacing, other servers) stays as they left it.
///
/// Each edit is checked before it is returned: the result must parse, and must equal the
/// original document with only that one entry changed. An edit that fails the check throws and
/// nothing is written.
enum JSONEdit {
    enum Failure: Error, Equatable {
        /// The file is not a JSON object, or `mcpServers` is not an object.
        case unexpectedShape
        /// The edited text did not match the intended change. Nothing should be written.
        case verificationFailed
    }

    static let section = "mcpServers"

    /// The servers in the document: name to (command, args). Throws for a document that is not
    /// a JSON object. An empty or whitespace-only document has no servers.
    static func servers(in text: String) throws -> [String: (command: String?, args: [String])] {
        guard let root = try parse(text) else { return [:] }
        guard let section = root[section] else { return [:] }
        guard let servers = section as? [String: Any] else { throw Failure.unexpectedShape }
        return servers.mapValues { value in
            let entry = value as? [String: Any]
            return (entry?["command"] as? String, entry?["args"] as? [String] ?? [])
        }
    }

    /// The document with `name` set to a stdio entry for `command` and `args`.
    static func setting(_ name: String, command: String, args: [String], in text: String) throws -> String {
        let entry: [String: Any] = ["command": command, "args": args]
        let original = try parse(text)
        var expected = original ?? [:]
        var servers = expected[section] as? [String: Any] ?? [:]
        if expected[section] != nil, !(expected[section] is [String: Any]) { throw Failure.unexpectedShape }
        servers[name] = entry
        expected[section] = servers

        let literal = "{ \"command\": \(quoted(command)), \"args\": [\(args.map(quoted).joined(separator: ", "))] }"
        var result: String
        if original == nil {
            result = "{\n  \(quoted(section)): {\n    \(quoted(name)): \(literal)\n  }\n}\n"
        } else {
            var scanner = Scanner(text)
            let top = try scanner.members()
            if let existing = top.first(where: { $0.key == section }) {
                var inner = Scanner(text, from: existing.value.lowerBound)
                let entries = try inner.members()
                if let old = entries.first(where: { $0.key == name }) {
                    result = text.replacingCharacters(in: old.value, with: literal)
                } else {
                    result = inserting(
                        "\(quoted(name)): \(literal)", into: text, objectAt: existing.value.lowerBound,
                        isEmpty: entries.isEmpty, indent: "    ", closingIndent: "  ")
                }
            } else {
                result = inserting(
                    "\(quoted(section)): {\n    \(quoted(name)): \(literal)\n  }", into: text,
                    objectAt: scanner.objectStart, isEmpty: top.isEmpty, indent: "  ", closingIndent: "")
            }
        }
        try verify(result, equals: expected)
        return result
    }

    /// The document without `name`. Returns the text unchanged when it is not there.
    static func removing(_ name: String, from text: String) throws -> String {
        guard let original = try parse(text), let section = original[section] else { return text }
        guard var servers = section as? [String: Any] else { throw Failure.unexpectedShape }
        guard servers[name] != nil else { return text }
        servers[name] = nil
        var expected = original
        expected[Self.section] = servers

        var scanner = Scanner(text)
        guard let outer = try scanner.members().first(where: { $0.key == Self.section }) else {
            throw Failure.verificationFailed
        }
        var inner = Scanner(text, from: outer.value.lowerBound)
        guard let member = try inner.members().first(where: { $0.key == name }) else {
            throw Failure.verificationFailed
        }
        var range = member.whole
        // Take one comma with the member: the one after it, or else the one before it.
        let after = text[range.upperBound...].firstIndex { !$0.isWhitespace }
        if let after, text[after] == "," {
            range = range.lowerBound..<text.index(after: after)
        } else if let before = text[..<range.lowerBound].lastIndex(where: { !$0.isWhitespace }), text[before] == "," {
            range = before..<range.upperBound
        }
        // Take the indentation and the line break that led to the member, so no blank line stays.
        var start = range.lowerBound
        while start > text.startIndex, " \t".contains(text[text.index(before: start)]) {
            start = text.index(before: start)
        }
        if start > text.startIndex, text[text.index(before: start)].isNewline { start = text.index(before: start) }
        let result = text.replacingCharacters(in: start..<range.upperBound, with: "")
        try verify(result, equals: expected)
        return result
    }

    // MARK: - Internals

    private static func parse(_ text: String) throws -> [String: Any]? {
        if text.allSatisfy(\.isWhitespace) { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw Failure.unexpectedShape
        }
        return object
    }

    private static func verify(_ text: String, equals expected: [String: Any]) throws {
        guard let actual = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            NSDictionary(dictionary: actual).isEqual(to: expected)
        else { throw Failure.verificationFailed }
    }

    private static func inserting(
        _ member: String, into text: String, objectAt brace: String.Index, isEmpty: Bool, indent: String,
        closingIndent: String
    ) -> String {
        let afterBrace = text.index(after: brace)
        if isEmpty {
            // `{}` or `{ }`: rebuild the inside of the object.
            let close = text[afterBrace...].firstIndex(of: "}") ?? afterBrace
            return text.replacingCharacters(in: afterBrace..<close, with: "\n\(indent)\(member)\n\(closingIndent)")
        }
        return text.replacingCharacters(in: afterBrace..<afterBrace, with: "\n\(indent)\(member),")
    }

    static func quoted(_ value: String) -> String {
        // JSONSerialization escapes for us; a fragment array keeps it valid on every OS version.
        let data = try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes])
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// Walks one JSON object and reports where each member sits. It trusts that the text already
    /// parsed as JSON, and still throws rather than read past the end.
    struct Scanner {
        struct Member {
            var key: String
            /// From the opening quote of the key to the end of the value.
            var whole: Range<String.Index>
            var value: Range<String.Index>
        }

        private let text: String
        private var index: String.Index
        private(set) var objectStart: String.Index

        init(_ text: String, from start: String.Index? = nil) {
            self.text = text
            index = start ?? text.startIndex
            objectStart = index
        }

        mutating func members() throws -> [Member] {
            skipSpace()
            guard peek() == "{" else { throw Failure.unexpectedShape }
            objectStart = index
            advance()
            var result: [Member] = []
            skipSpace()
            if peek() == "}" { return result }
            while true {
                skipSpace()
                let keyStart = index
                guard peek() == "\"" else { throw Failure.unexpectedShape }
                try skipString()
                let literal = String(text[keyStart..<index])
                guard let data = "[\(literal)]".data(using: .utf8),
                    let key = (try? JSONSerialization.jsonObject(with: data) as? [String])?.first
                else { throw Failure.unexpectedShape }
                skipSpace()
                guard peek() == ":" else { throw Failure.unexpectedShape }
                advance()
                skipSpace()
                let valueStart = index
                try skipValue()
                result.append(Member(key: key, whole: keyStart..<index, value: valueStart..<index))
                skipSpace()
                switch peek() {
                case ",": advance()
                case "}": return result
                default: throw Failure.unexpectedShape
                }
            }
        }

        private func peek() -> Character? { index < text.endIndex ? text[index] : nil }
        private mutating func advance() { index = text.index(after: index) }
        private mutating func skipSpace() { while let c = peek(), c.isWhitespace { advance() } }

        private mutating func skipString() throws {
            advance()
            while let c = peek() {
                advance()
                if c == "\\" {
                    guard peek() != nil else { break }
                    advance()
                } else if c == "\"" {
                    return
                }
            }
            throw Failure.unexpectedShape
        }

        private mutating func skipValue() throws {
            switch peek() {
            case "\"": try skipString()
            case "{", "[":
                var depth = 0
                while let c = peek() {
                    if c == "\"" {
                        try skipString()
                        continue
                    }
                    if c == "{" || c == "[" { depth += 1 }
                    if c == "}" || c == "]" { depth -= 1 }
                    advance()
                    if depth == 0 { return }
                }
                throw Failure.unexpectedShape
            case nil: throw Failure.unexpectedShape
            default:
                while let c = peek(), c != ",", c != "}", c != "]", !c.isWhitespace { advance() }
            }
        }
    }
}
