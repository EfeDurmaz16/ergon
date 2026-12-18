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
}

/// Something outside the app can already ask the app to do: the smallest facade copies it.
public struct Surface: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case urlHandler, commandList, scriptCommand, appIntents, notification }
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
}

public struct AppSurfaces: Codable, Sendable, Equatable {
    public var holders: [Holder]
    public var surfaces: [Surface]
    /// Imports of each file that declares a holder or surface, so a facade can import the same.
    public var imports: [String: [String]]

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
                            runner: required == 0 ? runs.name : nil))
                    }
                }
            }
            for global in file.globals where !global.isPrivate && !isConstant(global) {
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
        holders.sort { ($1.readers, $0.id) < ($0.readers, $1.id) }
        // Keep only the imports of files something points at.
        let used = Set(holders.map(\.file) + surfaces.map(\.file))
        return AppSurfaces(holders: holders, surfaces: surfaces, imports: imports.filter { used.contains($0.key) })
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
        for source in kept {
            for posted in AppSurfaces.distributedNotifications(in: source) {
                let short = posted.name.split(separator: ".").last.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"()")) ?? posted.name
                guard !found.surfaces.contains(where: { $0.id == "notification:\(short)" }) else { continue }
                found.surfaces.append(Surface(id: "notification:\(short)", kind: .notification,
                                              what: "Distributed notification the app listens for: any program can post it",
                                              file: source.path, line: posted.line, module: nil, names: nil, lookup: posted.name))
            }
        }
        return found
    }
}
