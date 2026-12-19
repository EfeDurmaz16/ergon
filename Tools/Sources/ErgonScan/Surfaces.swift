import Foundation

/// An object the app keeps for its whole run, and the expression that reaches it.
public struct Holder: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case shared, global, delegate }
    /// `shared:AccountManager`, `global:modules`, `delegate:AppDelegate`. Passed to `ergon facade new --over`.
    public var id: String
    public var kind: Kind
    /// Swift that evaluates to the object: `AccountManager.shared`, `modules`, `NSApp.delegate as? AppDelegate`.
    public var expression: String
    public var type: String?
    public var file: String
    public var line: Int
    public var module: String?
    /// How many scanned members read it. The objects the app leans on come first.
    public var readers: Int
    /// For a keyed store: the keys read at call sites, each with the call as written.
    public var keys: [StoreKey]? = nil
}

/// One key of a keyed store, as the app reads it.
public struct StoreKey: Codable, Sendable, Equatable {
    public var key: String
    /// The read as the app wrote it: `Store.shared.string(key: "cpu_usage", defaultValue: "")`.
    public var call: String
    /// The value type, when the accessor declares one.
    public var type: String?
    /// Names the key is built from, for a key written as `"\(module)@\(name)"`. Each becomes
    /// an argument of the read.
    public var parts: [String]? = nil
}

/// A plain field of an app record.
public struct RecordField: Codable, Sendable, Equatable {
    public var name: String
    public var type: String
}

/// A way from a kept object to a value of some type: `AccountManager.shared.defaultAccount`.
public struct HolderPath: Codable, Sendable, Equatable {
    /// Without arguments: `AccountManager.shared.existingAccount`.
    public var expression: String
    /// nil for a property.
    public var parameters: [Parameter]?
    public var isOptional: Bool
    public var isThrowing: Bool
}

/// Something outside the app can already ask the app to do: the smallest facade copies it.
public struct Surface: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case urlHandler, commandList, scriptCommand, appIntents, notification, commandServer, postedNotification }
    /// `url:AppDelegate.application(_:open:)`, `commands:WindowAction`.
    public var id: String
    public var kind: Kind
    public var what: String
    public var file: String
    public var line: Int
    public var module: String?
    /// For a command list: the names a caller may pass.
    public var names: [String]?
    /// For a command list: the enum, how a name becomes a case, and the member that runs one
    /// (nil when that member needs arguments scan cannot supply).
    public var type: String? = nil
    public var lookup: String? = nil
    public var runner: String? = nil
    /// For a command list: the app's own list of the commands that apply right now, such as
    /// `WindowAction.active`, when the enum has one.
    public var runtimeList: String? = nil
    /// For a command list: whether a case's name is its String raw value.
    public var rawString: Bool? = nil
    /// For a command server: the commands whose own code only reads (MoreSurfaces.swift). Only these
    /// may be bound as reads.
    public var readOnlyNames: [String]? = nil
}

public struct AppSurfaces: Codable, Sendable, Equatable {
    public var holders: [Holder]
    public var surfaces: [Surface]
    /// Imports of each file that declares a holder or surface, so a facade can import the same.
    public var imports: [String: [String]]
    /// The plain stored fields of each app record type, by simple type name.
    public var records: [String: [RecordField]] = [:]
    /// How to get a value of an app type from an object the app keeps, by simple type name.
    public var paths: [String: [HolderPath]] = [:]

    public static let plainTypes: Set<String> = ["String", "Int", "Double", "Bool", "Date", "URL", "UUID", "Float", "Int64", "TimeInterval"]

    /// `Account?`, `[Account]`, `Set<Account>` to `Account`.
    public static func core(_ type: String) -> String {
        var text = type.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("?") || text.hasSuffix("!") { text.removeLast() }
        if text.hasPrefix("["), text.hasSuffix("]"), !text.contains(":") { text = String(text.dropFirst().dropLast()) }
        for wrapper in ["Set<", "Array<", "Optional<"] where text.hasPrefix(wrapper) && text.hasSuffix(">") {
            text = String(text.dropFirst(wrapper.count).dropLast())
        }
        for prefix in ["any ", "some "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return text
    }

    static let instanceNames: Set<String> = ["shared", "default", "standard", "current", "main", "instance", "sharedInstance"]

    /// Sets `liveState` on every member whose body reads an object only the running app has.
    static func markLiveState(_ files: inout [FileRecords]) {
        let globals = Set(files.flatMap(\.globals).filter { !isConstant($0) }.map(\.name))
        let shared = Set(files.flatMap(\.containers).flatMap { container in container.staticInstances.map { "\(container.path.last ?? "").\($0.name)" } })
        guard !globals.isEmpty || !shared.isEmpty else {
            for fileIndex in files.indices {
                for memberIndex in files[fileIndex].members.indices where files[fileIndex].members[memberIndex].outsideReads.contains("NSApp.delegate") {
                    files[fileIndex].members[memberIndex].liveState = ["NSApp.delegate"]
                }
            }
            return
        }
        for fileIndex in files.indices {
            for memberIndex in files[fileIndex].members.indices {
                let member = files[fileIndex].members[memberIndex]
                // A type's own `shared` read inside that type is how a singleton hands itself out, not a reader.
                let own = member.enclosingPath.last.map { $0 + "." } ?? "\u{0}"
                let found = member.outsideReads.filter {
                    (shared.contains($0) && !$0.hasPrefix(own)) || globals.contains($0) || $0 == "NSApp.delegate"
                }
                if !found.isEmpty { files[fileIndex].members[memberIndex].liveState = found.sorted() }
            }
        }
    }

    /// Sets `silentErrors`: thrown types declared in the scanned source that conform to neither
    /// `LocalizedError` nor a refusal protocol. Types from elsewhere are left alone, unknown.
    static func markSilentErrors(_ files: inout [FileRecords]) {
        var conformances: [String: Set<String>] = [:]
        for container in files.flatMap(\.containers) {
            conformances[container.path.last ?? "", default: []].formUnion(container.inherited)
        }
        let readable: Set<String> = ["LocalizedError", "ToolRefusal", "CustomNSError", "InputRejected"]
        for fileIndex in files.indices {
            for memberIndex in files[fileIndex].members.indices {
                let silent = files[fileIndex].members[memberIndex].thrown.filter { name in
                    guard let inherited = conformances[name] else { return false }
                    return inherited.isDisjoint(with: readable) && !inherited.contains { $0.hasSuffix("Refusal") }
                }
                if !silent.isEmpty { files[fileIndex].members[memberIndex].silentErrors = silent.sorted() }
            }
        }
    }

    /// Fills `keys` on shared holders the app reads by a literal key: `Store.shared.bool(key: "dock", defaultValue: false)`.
    mutating func readStoreKeys(_ sources: [SourceFile], _ files: [FileRecords]) {
        let writes = ["set", "insert", "remove", "delete", "save", "add", "update", "register", "reset", "clear", "post", "send"]
        for index in holders.indices where holders[index].kind == .shared {
            let expression = holders[index].expression
            let escaped = NSRegularExpression.escapedPattern(for: expression)
            guard let pattern = try? NSRegularExpression(pattern: escaped + #"\s*\.\s*(\w+)\(\s*(?:\w+\s*:\s*)?(?:"((?:[^"\\\n]|\\\([\w.]+\)){1,80})"|((?:\w+)?(?:\.\w+)+))\s*[,)]"#) else { continue }
            var keys: [StoreKey] = []
            for source in sources where source.text.contains(expression) {
                let text = source.text as NSString
                for match in pattern.matches(in: source.text, range: NSRange(location: 0, length: text.length)) {
                    let method = text.substring(with: match.range(at: 1))
                    let literal = match.range(at: 2).location != NSNotFound
                    let written = text.substring(with: match.range(at: literal ? 2 : 3))
                    // `"\(module)@\(name)"` is filed as `{module}@{name}`; a constant by its last name.
                    var parts: [String] = []
                    var key = written
                    if literal, written.contains("\\(") {
                        let pieces = written.components(separatedBy: "\\(")
                        key = pieces[0]
                        for piece in pieces.dropFirst() {
                            guard let close = piece.firstIndex(of: ")") else { continue }
                            let name = String(piece[..<close])
                            guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { parts = ["\u{0}"]; break }
                            parts.append(name)
                            key += "{\(name)}" + piece[piece.index(after: close)...]
                        }
                        if parts == ["\u{0}"] { continue }
                    } else if !literal {
                        key = written.split(separator: ".").last.map(String.init) ?? written
                    }
                    guard !writes.contains(where: { method.lowercased().hasPrefix($0) }), !keys.contains(where: { $0.key == key }) else { continue }
                    // The whole call, to its closing parenthesis.
                    var depth = 0
                    var end = match.range.location
                    var closed = false
                    while end < text.length, end - match.range.location < 300 {
                        let character = text.character(at: end)
                        if character == 40 { depth += 1 }
                        if character == 41 { depth -= 1; if depth == 0 { closed = true; break } }
                        if character == 10 { break }
                        end += 1
                    }
                    guard closed else { continue }
                    let call = text.substring(with: NSRange(location: match.range.location, length: end - match.range.location + 1))
                    let type = holders[index].type
                    let returns = files.flatMap(\.members).first { $0.enclosingPath.joined(separator: ".") == type && $0.name == method }?.signature
                    let generic = returns.map { !$0.genericParameters.isEmpty } ?? true
                    keys.append(StoreKey(key: key, call: call, type: generic ? nil : returns?.returnType, parts: parts.isEmpty ? nil : parts))
                }
            }
            // Two literal reads is a habit, one may be chance.
            if keys.count >= 2 { holders[index].keys = Array(keys.sorted { $0.key < $1.key }.prefix(60)) }
        }
    }

    /// Names other programs can post to the app: observers on the distributed notification center.
    static func distributedNotifications(in source: SourceFile) -> [(name: String, line: Int)] {
        guard source.text.contains("DistributedNotificationCenter"),
              let pattern = try? NSRegularExpression(pattern: #"DistributedNotificationCenter\s*\.\s*default\(\)\s*\.\s*(?:addObserver|publisher|notifications)\s*\([\s\S]{0,200}?\b(?:name|forName|for|named)\s*:\s*([^,)\n]+)"#) else { return [] }
        let text = source.text as NSString
        return pattern.matches(in: source.text, range: NSRange(location: 0, length: text.length)).map { match in
            let name = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let line = text.substring(to: match.range.location).components(separatedBy: "\n").count
            return (name, line)
        }
    }

    /// A file-scope `let` with a literal value is a constant, not an object the app keeps.
    static func isConstant(_ global: GlobalRaw) -> Bool {
        guard let value = global.initializerText else { return false }
        if value.hasPrefix("\"") || value == "true" || value == "false" || Double(value) != nil { return true }
        let plain: Set<String> = ["String", "Int", "Double", "Bool", "TimeInterval", "CGFloat", "Float", "Int64", "UInt"]
        return global.typeText.map(plain.contains) ?? false
    }

    static func collect(_ files: [FileRecords]) -> AppSurfaces {
        var holders: [Holder] = []
        var surfaces: [Surface] = []
        let declared = files.flatMap(\.containers).filter { $0.kind != .extension }
        let classNames = Set(declared.filter { $0.kind == .class || $0.kind == .actor }.compactMap(\.path.last))
        var imports: [String: [String]] = [:]
        let reads = files.flatMap(\.members).flatMap(\.liveState)
        func readers(_ expression: String) -> Int { reads.filter { $0 == expression }.count }

        for file in files {
            for container in file.containers where container.kind != .extension && !container.isPrivate {
                let simple = container.path.last ?? ""
                for instance in container.staticInstances {
                    let expression = "\(container.qualifiedName).\(instance.name)"
                    holders.append(Holder(id: "shared:\(container.qualifiedName)" + (instance.name == "shared" ? "" : ".\(instance.name)"), kind: .shared,
                                          expression: expression, type: container.qualifiedName, file: container.file, line: container.line,
                                          module: container.moduleHint, readers: readers("\(simple).\(instance.name)")))
                }
                // An object of one of the app's own classes that a type keeps for the whole run.
                for object in container.staticObjects {
                    guard let type = object.typeText, files.contains(where: { $0.containers.contains { $0.qualifiedName == type && $0.kind == .class } }) else { continue }
                    holders.append(Holder(id: "global:\(simple).\(object.name)", kind: .global, expression: "\(container.qualifiedName).\(object.name)",
                                          type: type, file: container.file, line: container.line, module: container.moduleHint,
                                          readers: readers("\(simple).\(object.name)")))
                }
                if container.inherited.contains("NSApplicationDelegate") || container.inherited.contains("UIApplicationDelegate") {
                    holders.append(Holder(id: "delegate:\(simple)", kind: .delegate, expression: "NSApp.delegate as? \(container.qualifiedName)",
                                          type: container.qualifiedName, file: container.file, line: container.line, module: container.moduleHint,
                                          readers: readers("NSApp.delegate")))
                }
                if container.inherited.contains("NSScriptCommand") {
                    surfaces.append(Surface(id: "script:\(simple)", kind: .scriptCommand, what: "AppleScript command class \(simple)",
                                            file: container.file, line: container.line, module: container.moduleHint, names: nil))
                }
                // An enum of named actions with a member that runs one: the app's own command list.
                let cases = container.enumCases.filter { !$0.hasAssociatedValues }.map(\.name)
                if container.kind == .enum, cases.count >= 4 {
                    let runs = file.members.first { member in
                        member.enclosingPath == container.path && member.kind == .function && !member.signature.isStatic
                            && ["run", "perform", "execute", "post", "send", "trigger", "invoke", "fire"].contains { member.name.lowercased().hasPrefix($0) }
                    }
                    if let runs {
                        let raw = container.inherited.contains("String")
                        let iterable = container.inherited.contains("CaseIterable")
                        let required = runs.parameters.filter { $0.model.defaultValue == nil }.count
                        surfaces.append(Surface(
                            id: "commands:\(simple)", kind: .commandList,
                            what: "\(cases.count) named commands, each run with \(simple).\(runs.name)",
                            file: container.file, line: container.line, module: container.moduleHint, names: cases,
                            type: container.qualifiedName,
                            lookup: raw ? "\(container.qualifiedName)(rawValue: name)"
                                : iterable ? "\(container.qualifiedName).allCases.first(where: { \"\\($0)\" == name })" : nil,
                            runner: required == 0 ? runs.name : nil,
                            runtimeList: file.members.first { member in
                                member.enclosingPath == container.path && member.signature.isStatic && member.name != "allCases"
                                    && ["[Self]", "[\(simple)]", "[\(container.qualifiedName)]"].contains(member.signature.returnType ?? "")
                                    && member.parameters.isEmpty
                            }.map { "\(container.qualifiedName).\($0.name)" },
                            rawString: raw))
                    }
                }
            }
            // Top-level code of an executable: its variables are locals of `main`, not objects an app keeps.
            let isMain = (file.globals.first?.file as NSString?)?.lastPathComponent == "main.swift"
            for global in file.globals where !global.isPrivate && !isConstant(global) && !isMain {
                // A `let` of a value type cannot change, so there is nothing live to read from it.
                let named = core(global.typeText ?? String((global.initializerText ?? "").prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "[" }))
                guard global.isVar || classNames.contains(named) else { continue }
                holders.append(Holder(id: "global:\(global.name)", kind: .global, expression: global.name, type: global.typeText,
                                      file: global.file, line: global.line, module: global.moduleHint, readers: readers(global.name)))
            }
            for member in file.members where member.kind == .function {
                let labels = member.parameters.map { $0.model.label ?? "_" }
                let isURL = (member.name == "application" && labels.contains("open"))
                    || ["handleGetURLEvent", "handleURLEvent", "handleURL", "handleUrl", "handleOpenURL", "handleDeepLink"].contains(member.name)
                guard isURL else { continue }
                let owner = member.enclosingPath.joined(separator: ".")
                surfaces.append(Surface(id: "url:\(owner.isEmpty ? "" : owner + ".")\(member.name)", kind: .urlHandler,
                                        what: "URL handler: what a link into the app can already do",
                                        file: member.file, line: member.line, module: member.moduleHint, names: nil))
            }
            if !file.imports.isEmpty, let path = file.containers.first?.file ?? file.members.first?.file ?? file.globals.first?.file {
                imports[path] = file.imports
            }
        }
        let intents = files.flatMap(\.containers).filter { $0.inherited.contains { $0.hasSuffix("AppIntent") } }
        if let first = intents.first {
            surfaces.append(Surface(id: "intents", kind: .appIntents, what: "\(intents.count) App Intents: already candidates, add them with `ergon add`",
                                    file: first.file, line: first.line, module: first.moduleHint, names: nil))
        }
        // Records: what a result of an app type can be flattened to.
        var records: [String: [RecordField]] = [:]
        for container in declared where container.kind == .struct || container.kind == .class || container.kind == .actor {
            let fields = container.storedProperties.compactMap { property -> RecordField? in
                // A type written out, or one a literal gives away (`var frame = "0,0"`).
                var inferred: String?
                if case let .named(path, arguments)? = property.type, arguments.isEmpty, path.count == 1 { inferred = path[0] }
                guard let type = property.typeText ?? inferred, plainTypes.contains(core(type)), !type.hasPrefix("[") else { return nil }
                return RecordField(name: property.name, type: type)
            }
            if let name = container.path.last, !fields.isEmpty { records[name] = Array(fields.prefix(8)) }
        }
        // Paths: how a kept object hands out a value of an app type.
        var paths: [String: [HolderPath]] = [:]
        let declaredNames = Set(declared.compactMap(\.path.last))
        for holder in holders where holder.kind != .global {
            guard let type = holder.type else { continue }
            let base = holder.kind == .delegate ? "source" : holder.expression
            for container in files.flatMap(\.containers) where container.qualifiedName == type {
                for property in container.storedProperties {
                    // `var defaultAccount = Account()` has no annotation: the initializer names the type.
                    var written = property.typeText
                    if written == nil, case let .named(path, arguments)? = property.type, arguments.isEmpty { written = path.joined(separator: ".") }
                    written = written ?? property.madeType
                    guard let text = written, !text.hasPrefix("["), declaredNames.contains(core(text)) else { continue }
                    paths[core(text), default: []].append(HolderPath(expression: "\(base).\(property.name)", parameters: nil,
                                                                    isOptional: text.hasSuffix("?") || text.hasSuffix("!"), isThrowing: false))
                }
            }
            for member in files.flatMap(\.members) where member.enclosingPath.joined(separator: ".") == type && !member.signature.isStatic {
                guard let text = member.signature.returnType, !text.hasPrefix("["), !text.hasPrefix("Set<"), declaredNames.contains(core(text)),
                      member.signature.accessLevel != "private", member.signature.accessLevel != "fileprivate", !member.signature.isAsync,
                      member.parameters.count <= 2, member.parameters.allSatisfy({ plainTypes.contains(core($0.model.type)) }) else { continue }
                paths[core(text), default: []].append(HolderPath(
                    expression: "\(base).\(member.name)", parameters: member.kind == .function ? member.parameters.map(\.model) : nil,
                    isOptional: text.hasSuffix("?") || text.hasSuffix("!"), isThrowing: member.signature.throwsKind != .none))
            }
        }
        // Finders: a type's own way from an id to one of its records, `Account.article(id:)`,
        // filed under "Account>Article" and written against `source`.
        for member in files.flatMap(\.members) where member.kind == .function && !member.signature.isStatic && member.parameters.count == 1 {
            guard let text = member.signature.returnType, !text.hasPrefix("["), declaredNames.contains(core(text)),
                  core(member.parameters[0].model.type) == "String", !member.enclosingPath.isEmpty,
                  member.signature.accessLevel != "private", member.signature.accessLevel != "fileprivate", !member.signature.isAsync else { continue }
            paths["\(member.enclosingPath.joined(separator: "."))>\(core(text))", default: []].append(HolderPath(
                expression: "source.\(member.name)", parameters: member.parameters.map(\.model),
                isOptional: text.hasSuffix("?"), isThrowing: member.signature.throwsKind != .none))
        }
        holders.sort { ($1.readers, $0.id) < ($0.readers, $1.id) }
        // Keep only the imports of files something points at.
        let used = Set(holders.map(\.file) + surfaces.map(\.file))
        return AppSurfaces(holders: holders, surfaces: surfaces, imports: imports.filter { used.contains($0.key) }, records: records, paths: paths)
    }
}

extension ErgonScanner {
    /// The objects the app keeps and the outside commands it already answers, for `ergon facade`.
    /// Reads files only, like `scan(root:)`.
    public static func surfaces(root: String, options: ScanOptions = ScanOptions()) throws -> AppSurfaces {
        let walk = try FileWalker.walk(root: root, options: options)
        return surfaces(sources: walk.files, options: options)
    }

    /// The path and text of the scanned file with this name, if there is one.
    public static func sourceFile(named name: String, root: String) throws -> (path: String, text: String)? {
        try FileWalker.walk(root: root, options: ScanOptions()).files
            .first { ($0.path as NSString).lastPathComponent == name }.map { ($0.path, $0.text) }
    }

    public static func surfaces(sources: [SourceFile], options: ScanOptions = ScanOptions()) -> AppSurfaces {
        let kept = sources.sorted { $0.path < $1.path }.filter { source in
            !String(decoding: source.text.utf8.prefix(512), as: UTF8.self).contains(generatedMarker)
                && (options.includeTests || !isTestFile(source)) && (source.path as NSString).lastPathComponent != "Package.swift"
        }
        var records = parseRecords(kept)
        AppSurfaces.markLiveState(&records)
        var found = AppSurfaces.collect(records)
        found.readStoreKeys(kept, records)
        for source in kept {
            for posted in AppSurfaces.distributedNotifications(in: source) {
                let short = posted.name.split(separator: ".").last.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"()")) ?? posted.name
                guard !found.surfaces.contains(where: { $0.id == "notification:\(short)" }) else { continue }
                found.surfaces.append(Surface(id: "notification:\(short)", kind: .notification,
                                              what: "Distributed notification the app listens for: any program can post it",
                                              file: source.path, line: posted.line, module: nil, names: nil, lookup: posted.name))
            }
        }
        // Command servers and self-posted notifications: MoreSurfaces.swift.
        found.surfaces += MoreSurfaces.detect(kept, module: moduleHint).filter { more in !found.surfaces.contains { $0.id == more.id } }
        return found
    }
}
