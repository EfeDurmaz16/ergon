import ErgonVerify
import Foundation

/// Edits the `mcpServers` object of a JSON client config as text.
///
/// The file is never decoded and encoded again: that would reorder keys and reformat a file
/// the user or the client owns. Only the bytes of the one entry change; everything else,
/// including other servers, stays byte for byte.
public enum JSONConfig {
    public static let serversKey = "mcpServers"

    /// Every stdio server in the file, by name. Entries without a `command` (remote servers)
    /// are left out. Throws when the text is not a JSON object.
    public static func servers(in text: String) throws -> [String: ServerEntry] {
        guard !text.allSatisfy(\.isWhitespace) else { return [:] }
        let root = try parseRoot(text)
        guard let value = root[serversKey] else { return [:] }
        guard let object = value.objectValue else { throw ConnectError("\"\(serversKey)\" is not an object.") }
        var out: [String: ServerEntry] = [:]
        for (name, entry) in object {
            guard let command = entry["command"]?.stringValue else { continue }
            let args = (entry["args"]?.arrayValue ?? []).compactMap(\.stringValue)
            out[name] = ServerEntry(name: name, command: command, args: args)
        }
        return out
    }

    /// Whether any member of `mcpServers` has this name, stdio or not.
    public static func hasMember(_ name: String, in text: String) -> Bool {
        guard !text.allSatisfy(\.isWhitespace), let root = try? parseRoot(text) else { return false }
        return root[serversKey]?[name] != nil
    }

    /// The text with `entry` present under `mcpServers`. Returns the input unchanged when an
    /// entry of that name already has the same command and arguments, whatever else it holds.
    /// `text` is nil or blank for a file that does not exist yet.
    public static func upsert(_ entry: ServerEntry, in text: String?, type: String? = nil) throws -> String {
        guard let text, !text.allSatisfy(\.isWhitespace) else {
            let value = render(entry, type: type, indent: "    ", unit: "  ")
            return "{\n  \(quote(serversKey)): {\n    \(quote(entry.name)): \(value)\n  }\n}\n"
        }
        let parsed = try parseRoot(text)
        var scanner = Scanner(Array(text.utf8))
        let root = try scanner.object(at: scanner.skipWhitespace(0))
        let unit = root.members.first.map { indentUnit(scanner.bytes, member: $0) } ?? "  "

        guard let servers = root.members.last(where: { $0.key == serversKey }) else {
            let memberIndent = root.members.first.map { lineIndent(scanner.bytes, before: $0.keyStart) } ?? unit
            let value = render(entry, type: type, indent: memberIndent + unit, unit: unit)
            let block = "\(quote(serversKey)): {\n\(memberIndent + unit)\(quote(entry.name)): \(value)\n\(memberIndent)}"
            return insert(block, into: root, bytes: scanner.bytes, memberIndent: memberIndent, closingIndent: "")
        }
        guard scanner.bytes[servers.valueStart] == UInt8(ascii: "{") else {
            throw ConnectError("\"\(serversKey)\" is not an object.")
        }
        let object = try scanner.object(at: servers.valueStart)
        let closingIndent = lineIndent(scanner.bytes, before: servers.keyStart)
        let memberIndent = object.members.first.map { lineIndent(scanner.bytes, before: $0.keyStart) } ?? closingIndent + unit
        let value = render(entry, type: type, indent: memberIndent, unit: unit)

        if let existing = object.members.last(where: { $0.key == entry.name }) {
            let current = parsed[serversKey]?[entry.name]
            let sameArguments = (current?["args"]?.arrayValue ?? []) == entry.args.map(JSON.string)
            if current?["command"]?.stringValue == entry.command, sameArguments { return text }
            // Only the command and arguments change: what the user put beside them (env, cwd,
            // disabled) stays byte for byte.
            guard scanner.bytes[existing.valueStart] == UInt8(ascii: "{") else { throw ConnectError("\"\(entry.name)\" is not an object.") }
            let inner = try scanner.object(at: existing.valueStart)
            var bytes = scanner.bytes
            var edits: [(range: Range<Int>, text: String)] = []
            var missing: [String] = []
            let wanted = [("command", quote(entry.command)), ("args", "[" + entry.args.map(quote).joined(separator: ", ") + "]")]
            for (key, rendered) in wanted {
                if let member = inner.members.last(where: { $0.key == key }) {
                    edits.append((member.valueStart..<member.valueEnd, rendered))
                } else {
                    missing.append("\(quote(key)): \(rendered)")
                }
            }
            if !missing.isEmpty, let last = inner.members.last {
                let indent = lineIndent(bytes, before: last.keyStart)
                edits.append((last.valueEnd..<last.valueEnd, missing.map { ",\n\(indent)\($0)" }.joined()))
            }
            // From the end, so earlier offsets stay valid.
            for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
                bytes.replaceSubrange(edit.range, with: Array(edit.text.utf8))
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        return insert("\(quote(entry.name)): \(value)", into: object, bytes: scanner.bytes,
                      memberIndent: memberIndent, closingIndent: closingIndent)
    }

    /// The text without the entry `name`, or nil when the file has no stdio entry of that name.
    ///
    /// `exact` is true when adding the entry to the returned text gives `text` back byte for
    /// byte: the file is then as it was before `upsert` added it. A nil `text` with `exact` means
    /// the file held nothing else and did not exist before (or held only an empty object, which
    /// gives the same bytes). Otherwise (the entry was edited by
    /// hand, or others were added after it) the member is cut the plain way.
    public static func remove(_ name: String, in text: String, type: String? = nil) throws -> (text: String?, exact: Bool)? {
        guard let entry = try servers(in: text)[name] else { return nil }
        func proves(_ candidate: String?) -> Bool { (try? upsert(entry, in: candidate, type: type)) == text }
        if proves(nil) { return (nil, true) }
        var scanner = Scanner(Array(text.utf8))
        let bytes = scanner.bytes
        let root = try scanner.object(at: scanner.skipWhitespace(0))
        guard let servers = root.members.last(where: { $0.key == serversKey }),
              bytes[servers.valueStart] == UInt8(ascii: "{") else { return nil }
        let object = try scanner.object(at: servers.valueStart)
        guard let index = object.members.lastIndex(where: { $0.key == name }) else { return nil }

        /// The bytes without one member of `object`: back to the member before it, or to an empty object.
        func cut(_ index: Int, of object: Scanner.Object) -> String {
            var out = bytes
            if object.members.count == 1 {
                out.removeSubrange(object.start + 1..<object.end - 1)
            } else if index == object.members.count - 1 {
                out.removeSubrange(object.members[index - 1].valueEnd..<object.members[index].valueEnd)
            } else {
                out.removeSubrange(object.members[index].keyStart..<object.members[index + 1].keyStart)
            }
            return String(decoding: out, as: UTF8.self)
        }
        let plain = cut(index, of: object)
        var candidates = [plain]
        // The whole "mcpServers" member, when this entry is all it holds. A file that had an
        // empty "mcpServers" object gives the same bytes after `upsert` as one that had none,
        // so the two cannot be told apart: the one without is taken, as the likelier start.
        if object.members.count == 1, let rootIndex = root.members.lastIndex(where: { $0.key == serversKey }) {
            candidates.insert(cut(rootIndex, of: root), at: 0)
        }
        if let proven = candidates.first(where: proves) { return (proven, true) }
        return (plain, false)
    }

    // MARK: Rendering

    static func quote(_ value: String) -> String { JSON.string(value).compactText }

    static func render(_ entry: ServerEntry, type: String?, indent: String, unit: String) -> String {
        var lines: [String] = []
        if let type { lines.append("\(quote("type")): \(quote(type))") }
        lines.append("\(quote("command")): \(quote(entry.command))")
        lines.append("\(quote("args")): [" + entry.args.map(quote).joined(separator: ", ") + "]")
        return "{\n" + lines.map { indent + unit + $0 }.joined(separator: ",\n") + "\n\(indent)}"
    }

    /// Adds one member at the end of an object, keeping what is already there.
    private static func insert(_ member: String, into object: Scanner.Object, bytes: [UInt8],
                               memberIndent: String, closingIndent: String) -> String {
        var out = bytes
        if let last = object.members.last {
            out.insert(contentsOf: Array(",\n\(memberIndent)\(member)".utf8), at: last.valueEnd)
        } else {
            out.replaceSubrange(object.start + 1..<object.end - 1, with: Array("\n\(memberIndent)\(member)\n\(closingIndent)".utf8))
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The whitespace between the start of the line and `offset`, or "" when something else is there.
    private static func lineIndent(_ bytes: [UInt8], before offset: Int) -> String {
        var index = offset
        while index > 0, bytes[index - 1] == 0x20 || bytes[index - 1] == 0x09 { index -= 1 }
        guard index == 0 || bytes[index - 1] == 0x0A else { return "" }
        return String(decoding: bytes[index..<offset], as: UTF8.self)
    }

    private static func indentUnit(_ bytes: [UInt8], member: Scanner.Member) -> String {
        let indent = lineIndent(bytes, before: member.keyStart)
        return indent.isEmpty ? "  " : indent
    }

    private static func parseRoot(_ text: String) throws -> JSON {
        let value: JSON
        do { value = try JSON.parse(text) } catch { throw ConnectError("The file is not valid JSON.") }
        guard case .object = value else { throw ConnectError("The file is valid JSON but not an object.") }
        return value
    }
}

/// Finds byte ranges in JSON text that `JSON.parse` already accepted.
struct Scanner {
    struct Member { var key: String; var keyStart: Int; var valueStart: Int; var valueEnd: Int }
    struct Object { var start: Int; var end: Int; var members: [Member] }

    let bytes: [UInt8]
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func skipWhitespace(_ start: Int) -> Int {
        var index = start
        // A byte order mark some editors leave at the start.
        if index == 0, bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        return index
    }

    private func fail() -> ConnectError { ConnectError("The file is not valid JSON.") }

    /// The offset one past the string that opens at `start`.
    func stringEnd(_ start: Int) throws -> Int {
        var index = start + 1
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
            if bytes[index] == UInt8(ascii: "\"") { return index + 1 }
            index += 1
        }
        throw fail()
    }

    /// The offset one past the value that starts at `start`.
    func valueEnd(_ start: Int) throws -> Int {
        guard start < bytes.count else { throw fail() }
        switch bytes[start] {
        case UInt8(ascii: "\""): return try stringEnd(start)
        case UInt8(ascii: "{"): return try object(at: start).end
        case UInt8(ascii: "["):
            var index = skipWhitespace(start + 1)
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { return index + 1 }
            while true {
                index = skipWhitespace(try valueEnd(index))
                guard index < bytes.count else { throw fail() }
                if bytes[index] == UInt8(ascii: "]") { return index + 1 }
                guard bytes[index] == UInt8(ascii: ",") else { throw fail() }
                index = skipWhitespace(index + 1)
            }
        default:
            var index = start
            while index < bytes.count, !Array(",]} \t\r\n".utf8).contains(bytes[index]) { index += 1 }
            guard index > start else { throw fail() }
            return index
        }
    }

    func object(at start: Int) throws -> Object {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "{") else { throw fail() }
        var members: [Member] = []
        var index = skipWhitespace(start + 1)
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") { return Object(start: start, end: index + 1, members: []) }
        while true {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw fail() }
            let keyEnd = try stringEnd(index)
            guard let key = try? JSON.parse(Data(bytes[index..<keyEnd])).stringValue else { throw fail() }
            let colon = skipWhitespace(keyEnd)
            guard colon < bytes.count, bytes[colon] == UInt8(ascii: ":") else { throw fail() }
            let valueStart = skipWhitespace(colon + 1)
            let end = try valueEnd(valueStart)
            members.append(Member(key: key, keyStart: index, valueStart: valueStart, valueEnd: end))
            index = skipWhitespace(end)
            guard index < bytes.count else { throw fail() }
            if bytes[index] == UInt8(ascii: "}") { return Object(start: start, end: index + 1, members: members) }
            guard bytes[index] == UInt8(ascii: ",") else { throw fail() }
            index = skipWhitespace(index + 1)
        }
    }
}
