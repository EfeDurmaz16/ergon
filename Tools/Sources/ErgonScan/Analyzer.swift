// Pass 2: merge declarations from every file into one index, then assess each candidate.
// Everything here works on recorded data only.

let appIntentProtocols: Set<String> = [
    "AppIntent", "AudioPlaybackIntent", "AudioRecordingIntent", "AudioStartingIntent", "CameraCaptureIntent",
    "ControlConfigurationIntent", "DeleteIntent", "ForegroundContinuableIntent", "LiveActivityIntent",
    "LiveActivityStartingIntent", "OpenIntent", "PlayVideoIntent", "ProgressReportingIntent",
    "PushToTalkTransmissionIntent", "SetValueIntent", "ShowInAppSearchResultsIntent", "SnippetIntent",
    "SystemIntent", "URLRepresentableIntent", "WidgetConfigurationIntent", "UndoableIntent",
    "TargetContentProvidingIntent", "PredictableIntent", "CustomIntentMigratedAppIntent", "AssistantSchemaIntent",
]
let appEntityProtocols: Set<String> = [
    "AppEntity", "IndexedEntity", "TransientAppEntity", "URLRepresentableEntity", "FileEntity", "UniqueAppEntity",
]
let appIntentsPlumbing: Set<String> = [
    "AppEnum", "EntityQuery", "EntityStringQuery", "EntityPropertyQuery", "EnumerableEntityQuery",
    "DynamicOptionsProvider", "AppShortcutsProvider", "IndexedEntityQuery", "UniqueAppEntityQuery",
    "EntityQueryComparator", "AppIntentsPackage",
]
private let appIntentsMacros: Set<String> = ["@AppIntent", "@AppEntity", "@AppEnum"]

/// Framework types that are live objects, not values. A fresh instance is not the one the user sees.
private let liveObjectBases: Set<String> = [
    "NSView", "NSViewController", "NSWindowController", "NSWindow", "NSDocument", "NSResponder", "NSTextView",
    "NSApplication", "UIView", "UIViewController", "UIWindow", "UIResponder", "NSPersistentDocument",
    "NSHostingView", "NSHostingController", "UIHostingController", "NSDocumentController", "NSTableView",
    "NSOutlineView", "NSCollectionView", "NSScrollView", "NSControl", "NSButton", "NSTextField", "NSMenu",
    "NSPanel", "NSSplitViewController", "NSTabViewController", "NSAlert", "UITableViewController",
    "UICollectionViewController", "UINavigationController", "UITabBarController", "UIScene", "NSStatusItem",
    // The app delegate lives as long as the app. A second one made for a call would be a second
    // copy of the app's state.
    "NSApplicationDelegate",
]
/// Protocols of model classes that SwiftUI views observe. Like a document, the instance that
/// matters is the one a window shows, but unlike one it can often be created freely too.
private let liveModelBases: Set<String> = ["ObservableObject", "ReferenceFileDocument", "Observable"]
private let frameworkObjects: Set<String> = [
    "NSWindow", "NSView", "NSViewController", "NSDocument", "NSTextView", "NSImage", "NSColor", "NSFont",
    "UIView", "UIViewController", "UIImage", "UIColor", "UIFont", "View", "Color", "Image", "Font", "Any",
    "AnyObject", "NSMenuItem", "NSMenu", "NSEvent", "NSNotification", "Notification", "NSCoder",
    "NSWindowController", "NSResponder", "NSPasteboard", "NSAttributedString", "AttributedString",
    "CGRect", "CGPoint", "CGSize", "NSRect", "NSPoint", "NSSize", "IntentFile", "ModelContext", "NSManagedObjectContext",
]
/// Standard protocols whose extensions can take a plain JSON value as `self`.
private let valueWitnesses: [String: ErgonType] = [
    "StringProtocol": .string(swift: "String", format: nil),
    "BinaryInteger": .integer(swift: "Int"), "FixedWidthInteger": .integer(swift: "Int"),
    "SignedInteger": .integer(swift: "Int"), "SignedNumeric": .integer(swift: "Int"),
    "BinaryFloatingPoint": .number(swift: "Double"), "FloatingPoint": .number(swift: "Double"),
]

struct TypeEntry: Sendable {
    var container: ContainerRaw
    var kind: DeclKind { container.kind }
    var qualifiedName: String { container.qualifiedName }
}

enum Lookup {
    case found(TypeEntry)
    case alias(TypeRef)
    case ambiguous([String])
    case notFound
}

final class TypeIndex {
    private(set) var entries: [TypeEntry] = []
    private var byQualified: [String: [Int]] = [:]
    private var aliases: [String: TypeRef] = [:]
    private(set) var unresolvedExtensions: [String: ContainerRaw] = [:]
    /// Static members that return their own type with no required arguments, keyed by type.
    var factories: [String: [FactoryCall]] = [:]

    init(files: [FileRecords]) {
        var extensions: [ContainerRaw] = []
        for file in files {
            for container in file.containers {
                if container.kind == .extension { extensions.append(container); continue }
                let index = entries.count
                entries.append(TypeEntry(container: container))
                byQualified[container.qualifiedName, default: []].append(index)
            }
            aliases.merge(file.typeAliases) { first, _ in first }
        }
        for ext in extensions {
            switch lookupIndex(path: ext.path, from: [], file: ext.file, module: ext.moduleHint) {
            case let .some(index):
                entries[index].container.inherited += ext.inherited
                entries[index].container.inits += ext.inits
                entries[index].container.staticInstances += ext.staticInstances
                entries[index].container.intentParameters += ext.intentParameters
                entries[index].container.intentStatics.merge(ext.intentStatics) { first, _ in first }
            case .none:
                let key = ext.qualifiedName
                if var existing = unresolvedExtensions[key] {
                    existing.inherited += ext.inherited
                    existing.staticInstances += ext.staticInstances
                    unresolvedExtensions[key] = existing
                } else {
                    unresolvedExtensions[key] = ext
                }
            }
        }
    }

    private func choose(_ indices: [Int], file: String, module: String?) -> Int? {
        if indices.count == 1 { return indices[0] }
        let sameFile = indices.filter { entries[$0].container.file == file }
        if sameFile.count == 1 { return sameFile[0] }
        if let module {
            let sameModule = indices.filter { entries[$0].container.moduleHint == module }
            if sameModule.count == 1 { return sameModule[0] }
        }
        return nil
    }

    private func lookupIndex(path: [String], from enclosing: [String], file: String, module: String?) -> Int? {
        if case let .found(entry) = lookup(path: path, from: enclosing, file: file, module: module) {
            return byQualified[entry.qualifiedName]?.first { entries[$0].container.file == entry.container.file && entries[$0].container.line == entry.container.line }
        }
        return nil
    }

    func lookup(path: [String], from enclosing: [String], file: String, module: String?) -> Lookup {
        for depth in stride(from: enclosing.count, through: 0, by: -1) {
            let name = (Array(enclosing.prefix(depth)) + path).joined(separator: ".")
            if let indices = byQualified[name] {
                if let index = choose(indices, file: file, module: module) { return .found(entries[index]) }
                return .ambiguous(indices.map { "\(entries[$0].container.file):\(entries[$0].container.line)" }.sorted())
            }
            if let alias = aliases[name] { return .alias(alias) }
        }
        // Swift resolves a bare name through the enclosing scopes and the module top level only,
        // so another type's nested declaration with the same name is never a match.
        return .notFound
    }

    /// Protocol names from `targets` that `entry` adopts, directly or through protocols and
    /// superclasses declared in the scanned sources.
    func conformances(of entry: TypeEntry, in targets: Set<String>) -> [String] {
        var found: [String] = []
        var visited: Set<String> = [entry.qualifiedName]
        var queue: [(name: String, from: TypeEntry)] = entry.container.inherited.map { ($0, entry) }
        while !queue.isEmpty {
            let (name, from) = queue.removeFirst()
            let short = name.split(separator: ".").last.map(String.init) ?? name
            if targets.contains(short) {
                if !found.contains(short) { found.append(short) }
                continue
            }
            if case let .found(next) = lookup(path: name.split(separator: ".").map(String.init), from: from.container.path.dropLast().map { $0 },
                                              file: from.container.file, module: from.container.moduleHint),
               visited.insert(next.qualifiedName).inserted {
                queue += next.container.inherited.map { ($0, next) }
            }
        }
        return found
    }

    func inheritsLiveObject(_ entry: TypeEntry) -> Bool {
        liveObjectBase(of: entry) != nil
    }

    /// The live framework class `entry` descends from, such as `NSDocument`, or nil.
    func liveObjectBase(of entry: TypeEntry) -> String? {
        conformances(of: entry, in: liveObjectBases).first ?? liveModelBase(of: entry)
    }

    /// `ObservableObject`, `ReferenceFileDocument` or `Observable` when `entry` is a model class a
    /// SwiftUI window shows. The app has one per window or one in all, and a view holds it.
    func liveModelBase(of entry: TypeEntry) -> String? {
        if let base = conformances(of: entry, in: liveModelBases).first { return base }
        return entry.container.attributes.contains { $0 == "@Observable" || $0.hasPrefix("@Observable(") } ? "Observable" : nil
    }

    /// `PersistentModel` or `NSManagedObject` when `entry` is a stored record: a SwiftData `@Model`
    /// class or a Core Data entity class. No window "shows" one record, and a new instance is
    /// never the one the user means, so only the app can say which one a call is about.
    func liveRecordBase(of entry: TypeEntry) -> String? {
        if entry.container.attributes.contains(where: { $0 == "@Model" || $0.hasPrefix("@Model(") }) { return "PersistentModel" }
        return conformances(of: entry, in: ["NSManagedObject", "PersistentModel"]).first
    }

    /// Whether `name` is itself a live framework class, for extensions of one.
    /// `FileDocument` when `entry` is a value type document. A struct cannot be found again, but
    /// the window that edits it can hand out a binding to it.
    func liveValueBase(of entry: TypeEntry) -> String? {
        entry.kind == .struct ? conformances(of: entry, in: ["FileDocument"]).first : nil
    }

    func isLiveObjectBase(_ name: String) -> Bool {
        liveObjectBases.contains(name)
    }

    func isAppIntentsMember(_ entry: TypeEntry) -> Bool {
        if entry.container.attributes.contains(where: { attr in appIntentsMacros.contains { attr.hasPrefix($0) } }) { return true }
        return !conformances(of: entry, in: appIntentProtocols.union(appEntityProtocols).union(appIntentsPlumbing)).isEmpty
    }
}

// MARK: - Type mapping

enum Direction { case input, output }

struct MapContext {
    var enclosing: [String]
    var file: String
    var module: String?
    var genericNames: Set<String>
    var subject: String
    var direction: Direction
}

enum MapResult {
    case ok(ErgonType)
    case fail(BindingIssue)
}

struct TypeMapper {
    let index: TypeIndex

    func map(_ type: TypeRef, _ context: MapContext, visiting: Set<String> = [], depth: Int = 0) -> MapResult {
        if depth > 24 { return .fail(issue(.unsupportedType, context, "the type nests too deeply to describe", "use a flatter Codable struct")) }
        switch type {
        case let .optional(wrapped):
            if case let .ok(inner) = map(wrapped, context, visiting: visiting, depth: depth + 1) { return .ok(.optional(inner)) }
            return map(wrapped, context, visiting: visiting, depth: depth + 1)
        case let .array(element):
            switch map(element, context, visiting: visiting, depth: depth + 1) {
            case let .ok(inner): return .ok(.array(inner))
            case let .fail(issue): return .fail(issue)
            }
        case let .dictionary(key, value):
            guard case let .ok(keyType) = map(key, context, visiting: visiting, depth: depth + 1),
                  case .string = keyType else {
                return .fail(issue(.unsupportedType, context, "dictionary keys must be String to map to a JSON object", "use [String: Value]"))
            }
            switch map(value, context, visiting: visiting, depth: depth + 1) {
            case let .ok(inner): return .ok(.map(inner))
            case let .fail(issue): return .fail(issue)
            }
        case .function:
            return .fail(issue(.closureParameter, context, "a closure cannot be sent as JSON",
                               "add a wrapper function that supplies the closure itself and returns a value"))
        case .tuple:
            return .fail(issue(.tupleType, context, "tuples have no JSON form", "use a Codable struct with named fields"))
        case let .someOrAny(specifier, constraint):
            return .fail(issue(.opaqueOrExistentialType, context, "`\(specifier) \(describe(constraint))` has no single concrete JSON shape",
                               "use a concrete type, or add a wrapper that returns a concrete Codable value"))
        case .composition:
            return .fail(issue(.opaqueOrExistentialType, context, "protocol compositions have no single concrete JSON shape",
                               "use a concrete type"))
        case .metatype:
            return .fail(issue(.metatype, context, "a metatype cannot be sent as JSON", "take a String or enum that selects the type"))
        case let .other(text):
            return .fail(issue(.unsupportedType, context, "`\(text)` cannot be mapped to JSON", "use String, numbers, Bool, arrays, or a Codable struct"))
        case let .named(path, arguments):
            return mapNamed(path, arguments, context, visiting: visiting, depth: depth)
        }
    }

    private func mapNamed(_ path: [String], _ arguments: [TypeRef], _ context: MapContext, visiting: Set<String>, depth: Int) -> MapResult {
        let name = path.joined(separator: ".")
        if path.count == 1, context.genericNames.contains(name) {
            return .fail(issue(.genericParameter, context, "`\(name)` is a generic parameter with no concrete type",
                               "add a non-generic wrapper that uses a concrete type"))
        }
        if path.count == 1, let builtin = builtin(name) { return .ok(builtin) }
        if path == ["Self"], !context.enclosing.isEmpty {
            return map(.named(context.enclosing, []), MapContext(enclosing: [], file: context.file, module: context.module,
                                                                 genericNames: [], subject: context.subject, direction: context.direction),
                       visiting: visiting, depth: depth + 1)
        }
        if path.count == 1, name == "Never" {
            return .fail(issue(.unsupportedType, context, "`Never` has no value", "return a value or Void"))
        }

        switch index.lookup(path: path, from: context.enclosing, file: context.file, module: context.module) {
        case let .alias(target):
            return map(target, context, visiting: visiting, depth: depth + 1)
        case let .ambiguous(places):
            return .fail(issue(.ambiguousType, context, "`\(name)` matches more than one declaration: \(places.joined(separator: ", "))",
                               "rename one of them or qualify the reference with its enclosing type"))
        case .notFound:
            let short = path.last ?? name
            if short == "IntentFile" {
                return .fail(issue(.unsupportedType, context, "`IntentFile` carries file contents, which MCP clients do not send as a tool argument",
                                   "add a variant of the intent or a function that takes a file path or URL string"))
            }
            if let geometry = geometry(short) {
                // These encode themselves as bare arrays, so Ergon gives them named fields.
                // A parameter gets the same fields. Inside a Codable struct the struct decodes it itself.
                if context.direction == .output || visiting.isEmpty { return .ok(geometry) }
                return .fail(issue(.unsupportedType, context, "`\(name)` inside a Codable input decodes as a bare array, not as named fields",
                                   "take it as its own parameter, or store its numbers as separate properties"))
            }
            if frameworkObjects.contains(short) {
                return .fail(issue(.unsupportedType, context, "`\(name)` is a framework object, not a JSON value",
                                   "take an identifier or value the app can use to find the \(short), and look it up inside the function"))
            }
            return .fail(issue(.unsupportedType, context, "`\(name)` is not declared in the scanned sources and is not a standard JSON value type",
                               "use String, numbers, Bool, Date, URL, arrays, or a Codable struct declared in the app"))
        case let .found(entry):
            return mapEntry(entry, arguments, context, visiting: visiting, depth: depth)
        }
    }

    private func mapEntry(_ entry: TypeEntry, _ arguments: [TypeRef], _ context: MapContext, visiting: Set<String>, depth: Int) -> MapResult {
        let name = entry.qualifiedName
        if entry.container.isPrivate {
            return .fail(issue(.privateAccess, context, "type `\(name)` is private or fileprivate, so generated code cannot name it",
                               "make `\(name)` internal"))
        }
        if !entry.container.genericParameters.isEmpty {
            return .fail(issue(.genericParameter, context, "`\(name)` is generic", "add a wrapper that uses a concrete, non-generic Codable type"))
        }
        if !index.conformances(of: entry, in: appEntityProtocols).isEmpty {
            if context.direction == .input, !index.conformances(of: entry, in: ["TransientAppEntity"]).isEmpty {
                return .fail(issue(.unsupportedType, context, "`\(name)` is a TransientAppEntity, which has no identifier to look up",
                                   "take the values the entity carries as separate parameters"))
            }
            // Entities are passed by identifier. Their simple stored properties describe results.
            var properties: [ObjectProperty] = []
            if !visiting.contains(name) {
                var inner = context
                inner.enclosing = entry.container.path
                inner.file = entry.container.file
                inner.module = entry.container.moduleHint
                inner.genericNames = []
                inner.direction = .output
                for property in entry.container.storedProperties {
                    guard let type = property.type,
                          case let .ok(mapped) = map(type, inner, visiting: visiting.union([name]), depth: depth + 1) else { continue }
                    properties.append(ObjectProperty(name: property.name, type: mapped))
                }
            }
            return .ok(.entity(name: name, properties: properties))
        }

        switch entry.kind {
        case .protocol:
            return .fail(issue(.opaqueOrExistentialType, context, "`\(name)` is a protocol, so it has no single JSON shape", "use a concrete conforming type"))
        case .actor:
            return .fail(issue(.unsupportedType, context, "`\(name)` is an actor, not a value", "take an identifier and look the actor up inside the function"))
        case .enum:
            return mapEnum(entry, context, insideCodable: !visiting.isEmpty && context.direction == .input)
        case .struct, .class:
            if visiting.contains(name) { return .ok(.reference(name: name)) }
            let isInput = context.direction == .input
            if isInput, entry.container.inits.contains(where: { $0.labels == ["from"] }) {
                return .fail(issue(.customDecoding, context, "`\(name)` writes its own `init(from:)`, so its JSON shape cannot be read from its stored properties",
                                   "take a small Codable struct with synthesized conformance and convert it inside the function"))
            }
            // `CodingKeys` names the JSON keys and leaves out the properties that are not coded.
            var codingKeys: [String: String]?
            if case let .found(keys) = index.lookup(path: entry.container.path + ["CodingKeys"], from: [], file: entry.container.file, module: entry.container.moduleHint),
               keys.kind == .enum {
                codingKeys = Dictionary(keys.container.enumCases.map { ($0.name, $0.rawValue ?? $0.name) }, uniquingKeysWith: { first, _ in first })
            }
            var properties: [ObjectProperty] = []
            for property in entry.container.storedProperties {
                // Synthesized decoding never reads a `let` that already has a value.
                if isInput, property.isLet, property.hasInitializer { continue }
                var key = property.name
                if let codingKeys {
                    guard let coded = codingKeys[property.name] else { continue }
                    key = coded
                }
                if isInput, property.hasWrapper {
                    return .fail(issue(.customDecoding, context, "stored property `\(name).\(property.name)` has a property wrapper or macro, so how it decodes cannot be read from source",
                                       "take a small Codable struct with plain stored properties and convert it inside the function"))
                }
                guard let type = property.type else {
                    return .fail(issue(.unsupportedType, context, "stored property `\(name).\(property.name)` has no written type",
                                       "add a type annotation to `\(property.name)`"))
                }
                var inner = context
                inner.enclosing = entry.container.path
                inner.file = entry.container.file
                inner.module = entry.container.moduleHint
                inner.genericNames = []
                switch map(type, inner, visiting: visiting.union([name]), depth: depth + 1) {
                case let .ok(mapped): properties.append(ObjectProperty(name: key, type: mapped, swiftName: key == property.name ? nil : property.name))
                case let .fail(nested):
                    var wrapped = nested
                    wrapped.subject = context.subject
                    wrapped.message = "`\(name).\(property.name)`: " + nested.message
                    return .fail(wrapped)
                }
            }
            let needed: Set<String> = context.direction == .input ? ["Decodable", "Codable"] : ["Encodable", "Codable"]
            if index.conformances(of: entry, in: needed).isEmpty {
                return .fail(issue(.notCodable, context, "`\(name)` is not \(context.direction == .input ? "Decodable" : "Encodable")",
                                   "add `Codable` conformance to `\(name)`; its stored properties already map to JSON"))
            }
            return .ok(.object(name: name, properties: properties))
        case .extension:
            return .fail(issue(.unsupportedType, context, "`\(name)` could not be resolved", "use a concrete Codable type"))
        }
    }

    private func mapEnum(_ entry: TypeEntry, _ context: MapContext, insideCodable: Bool) -> MapResult {
        let name = entry.qualifiedName
        let stringRaw: Set<String> = ["String"]
        let intRaw: Set<String> = ["Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64"]
        let inherited = entry.container.inherited.map { $0.split(separator: ".").last.map(String.init) ?? $0 }
        let isAppEnum = inherited.contains("AppEnum")
        let raw = inherited.first { stringRaw.contains($0) || intRaw.contains($0) } ?? (isAppEnum ? "String" : nil)
        if entry.container.enumCases.contains(where: \.hasAssociatedValues) {
            return .fail(issue(.enumWithoutRawValue, context, "enum `\(name)` has cases with associated values",
                               "use an enum without associated values, or a Codable struct for the payload"))
        }
        guard let raw else {
            // A plain enum is sent by case name. Its own Codable form is an object per case, so a
            // Codable input that holds one would not decode the name.
            if insideCodable {
                return .fail(issue(.enumWithoutRawValue, context, "enum `\(name)` inside a Codable input has no raw value to decode from",
                                   "declare a raw value type: `enum \(entry.container.path.last ?? name): String`"))
            }
            if entry.container.enumCases.isEmpty {
                return .fail(issue(.enumWithoutRawValue, context, "enum `\(name)` has no cases", "use a type that has values"))
            }
            return .ok(.enumeration(name: name, rawType: "case", cases: entry.container.enumCases.map { EnumCaseValue(name: $0.name, rawValue: $0.name) }))
        }
        var cases: [EnumCaseValue] = []
        var next = 0
        for item in entry.container.enumCases {
            if stringRaw.contains(raw) {
                cases.append(EnumCaseValue(name: item.name, rawValue: item.rawValue ?? item.name))
            } else {
                if let explicit = item.rawValue, let value = Int(explicit) { next = value }
                cases.append(EnumCaseValue(name: item.name, rawValue: item.rawValue ?? String(next)))
                next += 1
            }
        }
        return .ok(.enumeration(name: name, rawType: stringRaw.contains(raw) ? "string" : "integer", cases: cases))
    }

    func builtin(_ name: String) -> ErgonType? {
        switch name {
        case "String", "Substring", "NSString": return .string(swift: name, format: nil)
        case "Character": return .string(swift: name, format: "character")
        case "Bool": return .boolean
        case "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64":
            return .integer(swift: name)
        case "Double", "Float", "CGFloat", "Float16", "Float32", "Float64", "TimeInterval":
            return .number(swift: name)
        case "Decimal": return .string(swift: name, format: "decimal")
        case "Date": return .string(swift: name, format: "date-time")
        case "URL": return .string(swift: name, format: "uri")
        case "UUID": return .string(swift: name, format: "uuid")
        case "Data": return .string(swift: name, format: "base64")
        case "Void": return .void
        default: return nil
        }
    }

    /// `NSRange`, and `CGSize`, `CGPoint` and `CGRect` under either name, as objects of their numbers.
    private func geometry(_ name: String) -> ErgonType? {
        func numbers(_ names: [String]) -> [ObjectProperty] { names.map { ObjectProperty(name: $0, type: .number(swift: "CGFloat")) } }
        switch name {
        case "NSRange":
            return .object(name: "NSRange", properties: [
                ObjectProperty(name: "location", type: .integer(swift: "Int")),
                ObjectProperty(name: "length", type: .integer(swift: "Int")),
            ])
        case "CGSize", "NSSize": return .object(name: "CGSize", properties: numbers(["width", "height"]))
        case "CGPoint", "NSPoint": return .object(name: "CGPoint", properties: numbers(["x", "y"]))
        case "CGRect", "NSRect":
            return .object(name: "CGRect", properties: [
                ObjectProperty(name: "origin", type: .object(name: "CGPoint", properties: numbers(["x", "y"]))),
                ObjectProperty(name: "size", type: .object(name: "CGSize", properties: numbers(["width", "height"]))),
            ])
        default: return nil
        }
    }

    private func issue(_ code: BindingIssue.Code, _ context: MapContext, _ message: String, _ fix: String) -> BindingIssue {
        BindingIssue(code: code, subject: context.subject, message: message, fix: fix)
    }

    func describe(_ type: TypeRef) -> String {
        switch type {
        case let .named(path, args): return path.joined(separator: ".") + (args.isEmpty ? "" : "<\(args.map(describe).joined(separator: ", "))>")
        case let .optional(t): return describe(t) + "?"
        case let .array(t): return "[\(describe(t))]"
        case let .dictionary(k, v): return "[\(describe(k)): \(describe(v))]"
        case .function: return "closure"
        case let .tuple(ts): return "(\(ts.map(describe).joined(separator: ", ")))"
        case let .someOrAny(s, t): return "\(s) \(describe(t))"
        case let .composition(ts): return ts.map(describe).joined(separator: " & ")
        case .metatype: return "metatype"
        case let .other(text): return text
        }
    }

    // MARK: Receivers

    /// A new instance of a live app object would not be the one the user sees.
    /// Why a class is one the running app owns, nil when nothing says so.
    static func appOwned(_ entry: TypeEntry) -> String? {
        let simple = entry.container.path.last ?? ""
        let delegates = ["NSApplicationDelegate", "UIApplicationDelegate", "NSWindowDelegate", "UNUserNotificationCenterDelegate"]
        if entry.container.inherited.contains(where: delegates.contains) || simple.hasSuffix("AppDelegate") {
            return "it is the app's delegate"
        }
        if entry.container.attributes.contains(where: { ["main", "NSApplicationMain", "UIApplicationMain"].contains($0) }) {
            return "it is the app's entry point"
        }
        if let effect = entry.container.inits.filter({ $0.requiredParameterCount == 0 }).flatMap(\.effects).first {
            return "its init() does work (\(effect.code.rawValue): \(effect.evidence))"
        }
        let roles = ["Controller", "Manager", "Coordinator", "Service", "Monitor", "Engine", "Core", "Player", "Server", "Daemon",
                     "Center", "Scheduler", "Watcher", "Observer", "Listener", "Delegate", "Session", "Runtime", "Registry"]
        if let role = roles.first(where: { simple.hasSuffix($0) && simple != $0 }) {
            return "a \(role.lowercased()) is normally one object the app keeps"
        }
        return nil
    }

    /// A static function to paste that reaches the app's own object. The one spot scan cannot
    /// know, where the app keeps it, is marked.
    static func ownedAccessor(_ entry: TypeEntry, member: MemberRaw) -> String? {
        guard member.kind == .function || member.kind == .computedProperty else { return nil }
        let type = entry.qualifiedName
        let isDelegate = appOwned(entry) == "it is the app's delegate"
        let instance = isDelegate ? "NSApp.delegate as? \(type)" : "<#the \(type) the app keeps#>"
        let parameters = member.signature.parameters.map { parameter -> String in
            let label = parameter.label.map { $0 == parameter.name ? $0 : "\($0) \(parameter.name)" } ?? "_ \(parameter.name)"
            return "\(label): \(parameter.type)"
        }.joined(separator: ", ")
        let arguments = member.signature.parameters.map { ($0.label.map { "\($0): " } ?? "") + $0.name }.joined(separator: ", ")
        let effects = (member.signature.isAsync ? " async" : "") + (member.signature.throwsKind != .none ? " throws" : "")
        let prefix = (member.signature.throwsKind != .none ? "try " : "") + (member.signature.isAsync ? "await " : "")
        let call = member.kind == .computedProperty ? member.name : "\(member.name)(\(arguments))"
        let returns = member.signature.returnType.flatMap { $0 == "Void" ? nil : $0 }
        let name = member.kind == .computedProperty ? member.name : member.name
        var lines = ["extension \(type) {"]
        if isDelegate {
            lines.append("    @MainActor static func \(name)ForTools(\(parameters))\(effects)\(returns.map { " -> \($0)?" } ?? "") {")
            lines.append("        \(returns == nil ? "" : "return ")\(prefix)(\(instance))?.\(call)")
        } else {
            lines.append("    @MainActor static func \(name)ForTools(\(parameters))\(effects)\(returns.map { " -> \($0)" } ?? "") {")
            lines.append("        let instance: \(type) = \(instance)")
            lines.append("        \(returns == nil ? "" : "return ")\(prefix)instance.\(call)")
        }
        lines += ["    }", "}"]
        return lines.joined(separator: "\n")
    }

    static func liveCaveat(_ type: String) -> String {
        "runs on the \(type) the user is working in, so `ergon add` needs `--receiver current` (Ergon finds it) or `--receiver hook` (your code finds it)"
    }

    func receiver(for member: MemberRaw, issues: inout [BindingIssue]) -> Receiver {
        guard let last = member.enclosingPath.last else {
            return Receiver(kind: .none, type: nil, strategies: [], instanceName: nil, valueType: nil, caveat: nil)
        }
        let typeName = member.enclosingPath.joined(separator: ".")
        let isStatic = member.signature.isStatic
        var receiver = Receiver(kind: isStatic ? .static : .instance, type: typeName, strategies: [], instanceName: nil, valueType: nil)

        let lookup = index.lookup(path: member.enclosingPath, from: [], file: member.file, module: member.moduleHint)
        var entry: TypeEntry?
        if case let .found(found) = lookup { entry = found }

        let isProtocolExtension = entry?.kind == .protocol || (entry == nil && valueWitnesses[last] != nil)
        let isGeneric = !(entry?.container.genericParameters.isEmpty ?? true) || !member.enclosingGenericParameters.isEmpty

        if isStatic {
            if isProtocolExtension {
                issues.append(BindingIssue(code: .protocolExtensionReceiver, subject: "receiver",
                                    message: "static member of protocol extension `\(typeName)` needs a concrete conforming type",
                                    fix: "call it from a static member of a concrete type"))
            } else if isGeneric {
                issues.append(BindingIssue(code: .genericReceiver, subject: "receiver", message: "`\(typeName)` is generic",
                                    fix: "add a non-generic wrapper on a concrete type"))
            } else {
                receiver.strategies = [.staticMember]
            }
            return receiver
        }

        let liveValue = entry.flatMap { index.liveValueBase(of: $0) }
        if member.signature.isMutating, liveValue == nil {
            issues.append(BindingIssue(code: .mutatingMember, subject: "declaration",
                                message: "a mutating member changes a value that generated code would then discard",
                                fix: "add a non-mutating function that takes the value and returns the new value"))
        }

        if entry == nil, let witness = valueWitnesses[last] ?? builtin(last), witness != .void {
            receiver.strategies = [.valueInput]
            receiver.valueType = witness
            return receiver
        }
        if entry == nil, index.isLiveObjectBase(last) {
            // An extension of a framework class, such as `extension NSTextView`.
            receiver.strategies = [.liveObject]
            receiver.liveBase = last
            receiver.caveat = Self.liveCaveat(last)
            return receiver
        }
        guard let entry else {
            issues.append(BindingIssue(code: .needsReceiver, subject: "receiver",
                                message: "instance member of `\(typeName)`, which is not declared in the scanned sources, so there is no known way to get an instance",
                                fix: "make it static, or add a static or top-level function that finds the right \(last) and calls it"))
            return receiver
        }
        if entry.kind == .protocol {
            issues.append(BindingIssue(code: .protocolExtensionReceiver, subject: "receiver",
                                message: "instance member of protocol extension `\(typeName)` needs a concrete conforming value",
                                fix: "call it from a static or shared member of a concrete type"))
            return receiver
        }
        if isGeneric {
            issues.append(BindingIssue(code: .genericReceiver, subject: "receiver", message: "`\(typeName)` is generic",
                                fix: "add a non-generic wrapper on a concrete type"))
            return receiver
        }

        if entry.kind == .actor { receiver.isActor = true }
        let simple = entry.container.path.last ?? ""
        let shared = entry.container.staticInstances.first { instance in
            if let type = instance.typeText { return type == simple || type == entry.qualifiedName || type == "Self" }
            guard let initializer = instance.initializerText else { return false }
            return [simple + "(", entry.qualifiedName + "(", "Self(", ".init(", simple + ".init("].contains { initializer.hasPrefix($0) }
        }
        if let shared {
            receiver.strategies.append(.sharedInstance)
            receiver.instanceName = shared.name
        }

        // An object the running app owns one of. Making another builds a second copy of whatever
        // it manages, and often does that work in `init`.
        let owned = entry.kind == .class || entry.kind == .actor ? Self.appOwned(entry) : nil
        let makes = ["make", "create", "new", "build", "start", "launch", "spawn"]
        if let factory = index.factories[entry.qualifiedName]?.first,
           owned == nil || !makes.contains(where: { factory.name.lowercased().hasPrefix($0) }) {
            receiver.strategies.append(.staticFactory)
            receiver.factory = factory
        }

        if entry.kind == .struct || entry.kind == .enum,
           case let .ok(valueType) = map(.named(entry.container.path, []), MapContext(
               enclosing: [], file: entry.container.file, module: entry.container.moduleHint, genericNames: [],
               subject: "receiver", direction: .input)) {
            receiver.strategies.append(.valueInput)
            receiver.valueType = valueType
        }

        let recordBase = entry.kind == .class ? index.liveRecordBase(of: entry) : nil
        let liveBase = entry.kind == .class ? recordBase ?? index.liveObjectBase(of: entry) : nil
        // A model class keeps its other ways in, such as `init()`, and they stay first, so what
        // bound before binds the same way. Only AppKit objects rule them out.
        let isModel = liveBase != nil && recordBase == nil && index.liveModelBase(of: entry) == liveBase
        let liveObject = liveBase != nil && !isModel
        if let liveBase, !isModel {
            receiver.strategies.append(.liveObject)
            receiver.liveBase = liveBase
            if receiver.strategies == [.liveObject] {
                receiver.caveat = recordBase == nil ? Self.liveCaveat(simple)
                    : "runs on a stored \(simple), so `ergon add` needs `--receiver hook`: your code returns the one a call means, usually the selected row"
            }
        }
        if !liveObject, entry.kind != .enum {
            let explicit = entry.container.inits
            // Prefer an init that neither suspends nor throws.
            let usable = explicit.filter { $0.requiredParameterCount == 0 && !$0.isPrivate && !$0.isFailable }
                .min { ($0.isAsync ? 1 : 0) + ($0.isThrowing ? 1 : 0) < ($1.isAsync ? 1 : 0) + ($1.isThrowing ? 1 : 0) }
            let hasNoArgInit = usable != nil
            if let usable, usable.isAsync || usable.isThrowing {
                receiver.initializer = FactoryCall(name: "init", isFunction: true, isAsync: usable.isAsync,
                                                   isThrowing: usable.isThrowing, isMainActor: false)
            }
            let synthesized = explicit.isEmpty && entry.container.storedProperties.allSatisfy { $0.hasInitializer || ($0.type?.isOptional == true && !$0.isLet) }
            if (hasNoArgInit || synthesized), owned == nil {
                receiver.strategies.append(.defaultInit)
                if receiver.strategies == [.defaultInit], entry.kind == .class || entry.kind == .actor {
                    receiver.caveat = "every call creates a new \(simple); it does not share state with the instance the app is using"
                }
            }
        }

        if let liveBase, isModel {
            receiver.strategies.append(.liveObject)
            receiver.liveBase = liveBase
            if receiver.strategies == [.liveObject] {
                receiver.caveat = Self.liveCaveat(simple)
            } else if receiver.strategies.first == .defaultInit {
                receiver.caveat = "every call creates a new \(simple); pass `--receiver current` to run on the one a window shows"
            }
        }

        if let liveValue {
            // A mutating member only makes sense on the document a window edits: any other
            // receiver would change a copy and drop it.
            if member.signature.isMutating { receiver.strategies = [] }
            if receiver.strategies.first == .defaultInit {
                receiver.caveat = "every call runs on a new \(simple); pass `--receiver current` to run on the document a window shows"
            }
            receiver.strategies.append(.liveObject)
            receiver.liveBase = liveValue
            if receiver.strategies == [.liveObject] { receiver.caveat = Self.liveCaveat(simple) }
        }

        if receiver.strategies.isEmpty, let owned {
            issues.append(BindingIssue(
                code: .needsReceiver, subject: "receiver",
                message: "instance member needs the app's own \(simple): \(owned), so a tool call must not create another one",
                fix: "add a static function in the app that calls this on the instance the app already has, and add that function instead",
                suggestion: Self.ownedAccessor(entry, member: member)))
        } else if receiver.strategies.isEmpty {
            let detail = "`\(typeName)` has no `static let shared`, no usable `init()`, and is not a JSON value"
            issues.append(BindingIssue(code: .needsReceiver, subject: "receiver", message: "instance member needs a receiver: " + detail,
                                fix: "make it static, add `static let shared`, or add a static function with no required arguments that returns the right \(simple)"))
        }
        return receiver
    }
}
