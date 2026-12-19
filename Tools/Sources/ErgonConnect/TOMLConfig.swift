import ErgonVerify
import Foundation

/// Edits one `[mcp_servers.<name>]` table of a Codex `config.toml` as text.
///
/// Only the `command` and `args` lines of that one table are written. Every other line of the
/// file, including other keys of the same table and its subtables, stays as it is.
public enum TOMLConfig {
    public static let serversKey = "mcp_servers"
    /// Starting a Mac app's binary can take longer than Codex's default of 10 seconds.
    public static let startupTimeout = 30

    /// Every stdio server declared as its own table, by name.
    public static func servers(in text: String) -> [String: ServerEntry] {
        let lines = split(text)
        var out: [String: ServerEntry] = [:]
        for table in tables(lines) where table.path.count == 2 && table.path[0] == serversKey {
            let body = Body(lines: lines, table: table)
            guard let command = body.command?.value else { continue }
            out[table.path[1]] = ServerEntry(name: table.path[1], command: command, args: body.args?.value ?? [])
        }
        return out
    }

    /// The text with `entry` present. Returns the input unchanged when the table already has
    /// the same command and arguments. `text` is nil for a file that does not exist yet.
    public static func upsert(_ entry: ServerEntry, in text: String?) throws -> String {
        let block = [
            "[\(serversKey).\(key(entry.name))]",
            "command = \(tomlString(entry.command))",
            "args = \(tomlArray(entry.args))",
            "startup_timeout_sec = \(startupTimeout)",
        ]
        guard let text, !text.allSatisfy(\.isWhitespace) else { return block.joined(separator: "\n") + "\n" }
        var lines = split(text)
        let all = tables(lines)
        try refuseOtherForms(of: entry.name, lines: lines, tables: all)

        guard let table = all.last(where: { $0.path == [serversKey, entry.name] }) else {
            var out = text
            if !out.hasSuffix("\n") { out += "\n" }
            if !out.hasSuffix("\n\n") { out += "\n" }
            return out + block.joined(separator: "\n") + "\n"
        }
        let body = Body(lines: lines, table: table)
        if body.command?.value == entry.command, (body.args?.value ?? []) == entry.args, body.args?.value != nil || entry.args.isEmpty {
            return text
        }
        // Replace from the bottom so earlier line numbers stay valid.
        var edits: [(range: Range<Int>, line: String)] = []
        var missing: [String] = []
        if let command = body.command { edits.append((command.range, block[1])) } else { missing.append(block[1]) }
        if let args = body.args { edits.append((args.range, block[2])) } else { missing.append(block[2]) }
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            lines.replaceSubrange(edit.range, with: [edit.line])
        }
        lines.insert(contentsOf: missing, at: table.header + 1)
        return lines.joined(separator: "\n")
    }

    /// The text without the table of `name`, or nil when there is none. `exact` and a nil
    /// `text` mean what they mean in ``JSONConfig/remove(_:in:type:)``. A feature flag that
    /// `enableFeature` turned on is a Codex setting and stays.
    public static func remove(_ name: String, in text: String) -> (text: String?, exact: Bool)? {
        let lines = split(text)
        let all = tables(lines)
        guard let table = all.last(where: { $0.path == [serversKey, name] }) else { return nil }
        let body = Body(lines: lines, table: table)
        let entry = body.command?.value.map { ServerEntry(name: name, command: $0, args: body.args?.value ?? []) }
        // The entry's subtables (`[mcp_servers.<name>.env]`) go with it, wherever they are in the
        // file: one left behind is a server with no command. The file is then not proven to be
        // as it was before, so it is reported as a plain cut.
        let nested = all.filter { $0.path.count > 2 && Array($0.path.prefix(2)) == [serversKey, name] }
        if !nested.isEmpty {
            var kept = lines
            for cut in ([table] + nested).sorted(by: { $0.header > $1.header }) { kept.removeSubrange(cut.header..<cut.end) }
            let joined = kept.joined(separator: "\n")
            return (joined.allSatisfy(\.isWhitespace) ? nil : joined, false)
        }
        func proves(_ candidate: String?) -> Bool {
            guard let entry else { return false }
            return (try? upsert(entry, in: candidate)) == text
        }
        if proves(nil) { return (nil, true) }
        let head = lines[..<table.header].joined(separator: "\n")
        let tail = table.end < lines.count ? lines[table.end...].joined(separator: "\n") : ""
        // `upsert` pads the end of the file with up to two line breaks before its table.
        var heads = [head]
        for _ in 0..<2 where heads.last!.hasSuffix("\n") { heads.append(String(heads.last!.dropLast())) }
        for candidate in heads.map({ $0 + tail }) where proves(candidate) { return (candidate, true) }
        let joined = head.isEmpty || tail.isEmpty ? head + tail : head + "\n" + tail
        return (joined, false)
    }

    // MARK: Feature flags

    /// Codex re-lists an open session's tools on `tools/list_changed` only with this feature
    /// on. It is off by default in Codex 0.172 and marked as in development there.
    public static let liveListFeature = "mcp_tool_list_changed"

    /// The lines that set `features.<name>`, as a dotted key before the first table or as a
    /// key of the `[features]` table, with the value when it is a plain boolean.
    private static func featureLines(_ name: String, lines: [String], tables: [Table]) -> [(index: Int, value: Bool?)] {
        var out: [(Int, Bool?)] = []
        func value(_ raw: String) -> Bool? {
            let word = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map {
                $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
            }
            return word == "true" ? true : word == "false" ? false : nil
        }
        for index in 0..<(tables.first?.header ?? lines.count) {
            if let pair = keyValue(lines[index]), pair.path == ["features", name] { out.append((index, value(pair.value))) }
        }
        for table in tables where table.path == ["features"] {
            for index in table.header + 1..<table.end {
                if let pair = keyValue(lines[index]), pair.path == [name] { out.append((index, value(pair.value))) }
            }
        }
        return out
    }

    /// Whether `features.<name>` is set to true.
    public static func isFeatureOn(_ name: String, in text: String) -> Bool {
        let lines = split(text)
        return featureLines(name, lines: lines, tables: tables(lines)).last?.value == true
    }

    /// The text with `features.<name> = true`, written in the form the file already uses for
    /// features. Unchanged when it is already on.
    public static func enableFeature(_ name: String, in text: String) -> String {
        var lines = split(text)
        let all = tables(lines)
        let existing = featureLines(name, lines: lines, tables: all)
        if existing.last?.value == true { return text }
        let firstHeader = all.first?.header ?? lines.count
        if let line = existing.last {
            let dotted = line.index < firstHeader
            lines[line.index] = (dotted ? "features." : "") + "\(name) = true"
        } else if let last = (0..<firstHeader).last(where: { keyValue(lines[$0])?.path.first == "features" }) {
            // Dotted `features.x` keys already define the table; a `[features]` header would clash.
            lines.insert("features.\(name) = true", at: last + 1)
        } else if let table = all.last(where: { $0.path == ["features"] }) {
            lines.insert("\(name) = true", at: table.header + 1)
        } else {
            var out = text
            if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
            if !out.isEmpty, !out.hasSuffix("\n\n") { out += "\n" }
            return out + "[features]\n\(name) = true\n"
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Reading

    struct Table { var path: [String]; var header: Int; var end: Int }

    /// One key of a table body: the lines it spans and its value when it is a form read here.
    struct Field<Value> { var range: Range<Int>; var value: Value? }

    struct Body {
        var command: Field<String>?
        var args: Field<[String]>?

        init(lines: [String], table: Table) {
            var index = table.header + 1
            while index < table.end {
                guard let (path, value) = keyValue(lines[index]), path.count == 1 else { index += 1; continue }
                var end = index + 1
                var text = value
                if path[0] == "args" {
                    // An array may run over several lines.
                    while depth(text) > 0, end < table.end { text += "\n" + lines[end]; end += 1 }
                    args = Field(range: index..<end, value: parseArray(text))
                } else if path[0] == "command" {
                    command = Field(range: index..<end, value: parseString(text)?.value)
                }
                index = end
            }
        }
    }

    static func split(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func tables(_ lines: [String]) -> [Table] {
        var out: [Table] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
            guard trimmed.hasPrefix("["), let close = closingBracket(trimmed) else { continue }
            let array = trimmed.hasPrefix("[[")
            let inner = trimmed[trimmed.index(trimmed.startIndex, offsetBy: array ? 2 : 1)..<close]
            guard let path = keyPath(String(inner)) else { continue }
            if !out.isEmpty { out[out.count - 1].end = index }
            out.append(Table(path: array ? path + ["[]"] : path, header: index, end: lines.count))
        }
        return out
    }

    /// The `]` that ends a header, skipping any inside a quoted key.
    private static func closingBracket(_ line: String) -> String.Index? {
        var quote: Character?
        var index = line.index(after: line.startIndex)
        while index < line.endIndex {
            let character = line[index]
            if let open = quote {
                if character == "\\", open == "\"" { index = line.index(after: index) } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "]" {
                return index
            }
            guard index < line.endIndex else { return nil }
            index = line.index(after: index)
        }
        return nil
    }

    /// `a.b."c d"` as its parts, or nil when it is not a key.
    static func keyPath(_ text: String) -> [String]? {
        var parts: [String] = []
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        while true {
            if rest.first == "\"" || rest.first == "'" {
                guard let parsed = parseString(String(rest)) else { return nil }
                parts.append(parsed.value)
                rest = rest.dropFirst(parsed.length)
            } else {
                let bare = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
                guard !bare.isEmpty else { return nil }
                parts.append(String(bare))
                rest = rest.dropFirst(bare.count)
            }
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            if rest.isEmpty { return parts }
            guard rest.first == "." else { return nil }
            rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        }
    }

    /// A `key = value` line as its key path and the raw text after the equals sign.
    static func keyValue(_ line: String) -> (path: [String], value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("[") else { return nil }
        var quote: Character?
        var previous: Character?
        for index in trimmed.indices {
            let character = trimmed[index]
            if let open = quote {
                if character == open, !(open == "\"" && previous == "\\") { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "=" {
                guard let path = keyPath(String(trimmed[..<index])) else { return nil }
                return (path, String(trimmed[trimmed.index(after: index)...]))
            }
            previous = character
        }
        return nil
    }

    /// How many `[` are still open, ignoring brackets inside strings and comments.
    static func depth(_ text: String) -> Int {
        var depth = 0
        var quote: Character?
        var previous: Character?
        var comment = false
        for character in text {
            if character == "\n" { comment = false; previous = character; continue }
            if comment { continue }
            if let open = quote {
                if character == open, !(open == "\"" && previous == "\\") { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" {
                comment = true
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
            }
            previous = previous == "\\" && character == "\\" ? nil : character
        }
        return depth
    }

    /// A basic or literal string at the start of `text`, and how many characters it took.
    static func parseString(_ text: String) -> (value: String, length: Int)? {
        let trimmed = text.drop(while: { $0 == " " || $0 == "\t" })
        let lead = text.count - trimmed.count
        guard let open = trimmed.first, open == "\"" || open == "'", !trimmed.hasPrefix("\"\"\""), !trimmed.hasPrefix("'''") else { return nil }
        var value = ""
        var index = trimmed.index(after: trimmed.startIndex)
        var length = 1
        while index < trimmed.endIndex {
            let character = trimmed[index]
            length += 1
            if character == open { return (value, lead + length) }
            if character == "\\", open == "\"" {
                index = trimmed.index(after: index)
                guard index < trimmed.endIndex else { return nil }
                length += 1
                switch trimmed[index] {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "r": value.append("\r")
                case "\"": value.append("\"")
                case "\\": value.append("\\")
                case "u", "U":
                    let digits = trimmed[index] == "u" ? 4 : 8
                    let hex = trimmed[trimmed.index(after: index)...].prefix(digits)
                    guard hex.count == digits, let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) else { return nil }
                    value.unicodeScalars.append(scalar)
                    index = trimmed.index(index, offsetBy: digits)
                    length += digits
                default: return nil
                }
            } else {
                value.append(character)
            }
            index = trimmed.index(after: index)
        }
        return nil
    }

    /// An array of strings, possibly over several lines with comments. nil for anything else.
    static func parseArray(_ text: String) -> [String]? {
        var rest = Substring(text)
        func skip() {
            while let first = rest.first {
                if first == "#" { rest = rest.drop(while: { $0 != "\n" }) } else if first.isWhitespace { rest = rest.dropFirst() } else { break }
            }
        }
        skip()
        guard rest.first == "[" else { return nil }
        rest = rest.dropFirst()
        var values: [String] = []
        while true {
            skip()
            if rest.first == "]" { rest = rest.dropFirst(); break }
            guard let parsed = parseString(String(rest)) else { return nil }
            values.append(parsed.value)
            rest = rest.dropFirst(parsed.length)
            skip()
            if rest.first == "," { rest = rest.dropFirst() } else if rest.first != "]" { return nil }
        }
        skip()
        return rest.isEmpty ? values : nil
    }

    // MARK: Writing

    /// A bare key when TOML allows it, a quoted one otherwise.
    static func key(_ name: String) -> String {
        let bare = !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        return bare ? name : tomlString(name)
    }

    /// TOML can declare the same server as dotted keys or an inline table. Appending a second
    /// definition would make the file invalid, so those are left to the user.
    private static func refuseOtherForms(of name: String, lines: [String], tables: [Table]) throws {
        let firstHeader = tables.first?.header ?? lines.count
        func refuse(_ index: Int) throws -> Never {
            throw ConnectError(
                "Line \(index + 1) already declares \(serversKey).\(key(name)) as a dotted key or inline table. "
                    + "Change it to a [\(serversKey).\(key(name))] table, or edit it by hand.")
        }
        for index in 0..<firstHeader {
            if let path = keyValue(lines[index])?.path, path.starts(with: [serversKey, name]) { try refuse(index) }
        }
        for table in tables where table.path == [serversKey] {
            for index in table.header + 1..<table.end {
                if let path = keyValue(lines[index])?.path, path.first == name { try refuse(index) }
            }
        }
    }
}
