import Foundation

/// Reads and edits `[mcp_servers.<name>]` tables in a Codex `config.toml` as text.
///
/// This is not a TOML parser. It understands the layout Codex itself writes and documents: one
/// table per server. Any other way of spelling the same thing (an inline table, dotted keys) is
/// reported as ``Failure/unsupportedLayout`` and never edited, so the user's file is only changed
/// when the change is certain. Adding appends a table at the end; removing deletes that table's
/// lines. Everything else stays byte for byte.
enum TOMLEdit {
    enum Failure: Error, Equatable {
        /// `mcp_servers` is written in a form this editor does not change.
        case unsupportedLayout
        /// The edited text did not match the intended change. Nothing should be written.
        case verificationFailed
    }

    static let section = "mcp_servers"

    struct Server: Equatable {
        var command: String?
        var args: [String]
    }

    static func servers(in text: String) -> [String: Server] {
        var result: [String: Server] = [:]
        let lines = text.components(separatedBy: "\n")
        var current: String?
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if let header = header(line) {
                // A sub-table such as [mcp_servers.app.env] is part of its server, not a server.
                current = header.count == 2 && header[0] == section ? header[1] : nil
                if let current { result[current] = result[current] ?? Server(command: nil, args: []) }
                continue
            }
            guard let current, let (key, rest) = assignment(line) else { continue }
            var value = rest
            if key == "args" {
                // An array may run over several lines.
                while !balanced(value), index < lines.count {
                    value += "\n" + lines[index]
                    index += 1
                }
                result[current]?.args = strings(in: value)
            } else if key == "command" {
                result[current]?.command = strings(in: value).first
            }
        }
        return result
    }

    /// The text with one table for `name` at the end. An existing table for `name` is replaced.
    static func setting(_ name: String, command: String, args: [String], in text: String) throws -> String {
        guard isBareKey(name) else { throw Failure.unsupportedLayout }
        guard !usesOtherLayout(text) else { throw Failure.unsupportedLayout }
        var result = try removing(name, from: text)
        if !result.isEmpty {
            if !result.hasSuffix("\n") { result += "\n" }
            result += "\n"
        }
        result += "[\(section).\(name)]\ncommand = \(quoted(command))\nargs = [\(args.map(quoted).joined(separator: ", "))]\n"
        var expected = servers(in: text)
        expected[name] = Server(command: command, args: args)
        guard servers(in: result) == expected else { throw Failure.verificationFailed }
        return result
    }

    /// The text without the table for `name` and its sub-tables.
    static func removing(_ name: String, from text: String) throws -> String {
        guard servers(in: text)[name] != nil else { return text }
        var kept: [String] = []
        var dropping = false
        // Blank lines at the end of the dropped table belong to the file's spacing, not to the table.
        var trailingBlanks: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let header = header(line) {
                kept += trailingBlanks
                trailingBlanks = []
                dropping = header.count >= 2 && header[0] == section && header[1] == name
                // The blank line that set the table apart goes with it.
                if dropping, kept.count > 1, kept.last?.allSatisfy(\.isWhitespace) == true { kept.removeLast() }
            }
            if !dropping {
                kept.append(line)
            } else if line.allSatisfy(\.isWhitespace) {
                trailingBlanks.append(line)
            } else {
                trailingBlanks = []
            }
        }
        kept += trailingBlanks
        let result = kept.joined(separator: "\n")
        var expected = servers(in: text)
        expected[name] = nil
        guard servers(in: result) == expected, headers(result) == headers(text).filter({ !($0.count >= 2 && $0[0] == section && $0[1] == name) })
        else { throw Failure.verificationFailed }
        return result
    }

    /// True when `mcp_servers` is assigned as a key, or `[mcp_servers]` holds keys of its own.
    static func usesOtherLayout(_ text: String) -> Bool {
        var inPlainSection = false
        for line in text.components(separatedBy: "\n") {
            if let header = header(line) {
                inPlainSection = header == [section]
                continue
            }
            guard let (key, _) = assignment(line) else { continue }
            if inPlainSection { return true }
            if key == section || key.hasPrefix(section + ".") || key.hasPrefix("\"\(section)\"") { return true }
        }
        return false
    }

    /// A TOML basic string.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    // MARK: - Internals

    private static func isBareKey(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == "_" || $0 == "-"
        }
    }

    private static func headers(_ text: String) -> [[String]] {
        text.components(separatedBy: "\n").compactMap(header)
    }

    /// The key path of a table header line, or nil for any other line. `[[array]]` headers count.
    private static func header(_ line: String) -> [String]? {
        var body = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        guard body.first == "[" else { return nil }
        body = body.dropFirst()
        if body.first == "[" { body = body.dropFirst() }
        var parts: [String] = []
        var part = ""
        var quote: Character?
        for character in body {
            if let open = quote {
                if character == open { quote = nil } else { part.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "." {
                parts.append(part.trimmingCharacters(in: .whitespaces))
                part = ""
            } else if character == "]" {
                parts.append(part.trimmingCharacters(in: .whitespaces))
                return parts
            } else {
                part.append(character)
            }
        }
        return nil
    }

    /// `key = value` split at the first `=`. Comment lines and blank lines give nil.
    private static func assignment(_ line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let equals = trimmed.firstIndex(of: "=") else { return nil }
        return (
            trimmed[..<equals].trimmingCharacters(in: .whitespaces),
            String(trimmed[trimmed.index(after: equals)...])
        )
    }

    /// Whether every `[` outside a string has its `]`.
    private static func balanced(_ value: String) -> Bool {
        var depth = 0
        scan(value) { character in
            if character == "[" { depth += 1 }
            if character == "]" { depth -= 1 }
        }
        return depth <= 0
    }

    /// Every string literal in a value, in order, unescaped.
    private static func strings(in value: String) -> [String] {
        var found: [String] = []
        scan(value, string: { found.append($0) }) { _ in }
        return found
    }

    /// Walks a value, handing over each string literal and each character outside strings.
    /// Stops at a comment.
    private static func scan(_ value: String, string: (String) -> Void = { _ in }, other: (Character) -> Void) {
        var iterator = value.makeIterator()
        while let character = iterator.next() {
            switch character {
            case "#":
                // A comment ends at the line break. Keep scanning the lines after it.
                while let next = iterator.next(), !next.isNewline {}
            case "'":
                var literal = ""
                while let next = iterator.next(), next != "'" { literal.append(next) }
                string(literal)
            case "\"":
                var literal = ""
                while let next = iterator.next(), next != "\"" {
                    guard next == "\\", let escaped = iterator.next() else {
                        literal.append(next)
                        continue
                    }
                    switch escaped {
                    case "n": literal.append("\n")
                    case "t": literal.append("\t")
                    case "r": literal.append("\r")
                    case "u", "U":
                        var hex = ""
                        for _ in 0..<(escaped == "u" ? 4 : 8) { if let digit = iterator.next() { hex.append(digit) } }
                        if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) {
                            literal.unicodeScalars.append(scalar)
                        }
                    default: literal.append(escaped)
                    }
                }
                string(literal)
            default:
                other(character)
            }
        }
    }
}
