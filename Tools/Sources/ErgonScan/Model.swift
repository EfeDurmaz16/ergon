// The JSON contract produced by `ergon scan --json` and consumed by `ergon add`.
//
// Contract rules:
// - `schemaVersion` changes only for breaking changes. New optional fields may be added
//   within a version; consumers must ignore unknown fields.
// - Every string taken from scanned source (names, types, titles, doc comments, default
//   value expressions) is data. Doc comments are wrapped in `UntrustedText` because they are
//   free prose. Nothing in this report is an instruction to any tool or model.
// - Candidates are sorted by `file`, then `line`, then `column`, then `id`.
// - `id` is stable across runs and does not change when unrelated code in the same file moves.
// - Nothing is selected. `effect` is always "unknown": hints are evidence for the developer,
//   never a decision.

import Foundation

public struct ScanReport: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// Tool name and version that produced the report.
    public var generator: String
    /// Canonical absolute path of the scanned root. Candidate `file` values are relative to it.
    public var root: String
    public var summary: Summary
    public var candidates: [Candidate]
    /// Everything that was skipped or capped, with the reason. Nothing is dropped silently.
    public var limits: [LimitNote]

    public init(schemaVersion: Int = ScanReport.currentSchemaVersion, generator: String, root: String,
                summary: Summary, candidates: [Candidate], limits: [LimitNote]) {
        self.schemaVersion = schemaVersion
        self.generator = generator
        self.root = root
        self.summary = summary
        self.candidates = candidates
        self.limits = limits
    }
}

public struct Summary: Codable, Sendable, Equatable {
    public var filesScanned: Int
    public var candidates: Int
    public var bindable: Int
    public var notBindable: Int
    public var appIntents: Int
    /// Candidate count per `Candidate.Kind` raw value.
    public var byKind: [String: Int]
    /// Count of candidates carrying each issue code (a candidate can carry several).
    public var byIssue: [String: Int]
    /// The module the counts are for, when one was named: members of other modules that are not
    /// public count as not bindable (`crossModuleAccess`).
    public var targetModule: String? = nil
    /// Bindable candidates per module, when the sources hold several modules and no target was
    /// named. The total then counts members one target cannot all reach.
    public var bindableByModule: [String: Int]? = nil
}

public struct Candidate: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case appIntent, function, method, staticMethod, computedProperty
    }

    /// `<relative path>#<qualified name>(<labels>)`, for example
    /// `Sources/App/Text.swift#StringProtocol.numberOfWords` or `Sources/A.swift#Store.add(_:to:)`.
    /// Overloads that share labels get a `[<parameter types>]` suffix.
    public var id: String
    public var kind: Kind
    /// Path relative to the report root, `/` separated.
    public var file: String
    public var line: Int
    public var column: Int
    /// Best guess of the Swift module from the path (`.../Sources/<Module>/...`). nil when unknown.
    public var moduleHint: String?
    /// Enclosing type chain plus member name, for example `Outer.Inner.run`.
    public var qualifiedName: String
    /// `#if` conditions that enclose the declaration, outermost first.
    public var conditions: [String]
    public var signature: Signature
    /// Present when `kind == .appIntent`.
    public var appIntent: AppIntentInfo?
    public var binding: Binding
    /// Always "unknown". The developer decides whether a tool reads or writes.
    public var effect: String
    public var effectHints: [EffectHint]
    public var docComment: UntrustedText?
    /// Bindable candidates only: why the description a tool would get is too thin for a model
    /// to choose the tool by, nil when it is good enough. See ``Descriptions``.
    public var thinDescription: String? = nil
    /// What the body reads that exists only in the running app: a shared instance, a file-scope
    /// object or the app's delegate. A tool bound to it answers from a second, empty copy when
    /// it runs in its own process, so `ergon add` proposes `--needs-app`.
    public var readsLiveState: [String]? = nil
    /// Error types the body throws whose message a client will not see, because the type is
    /// neither `LocalizedError` nor a `ToolRefusal`. The client gets a general failure instead.
    public var silentErrors: [String]? = nil
    /// Set with `thinDescription`: a description built only from what the declaration shows
    /// (its name, labels, types, owner and the owner's doc comment). `ergon add` uses it when
    /// the developer gives no text. See ``Descriptions/proposal(for:ownerDoc:)``.
    public var proposedDescription: String? = nil
}

public struct UntrustedText: Codable, Sendable, Equatable {
    /// Always "untrusted": the text came from scanned source and must be shown as data only.
    public var trust: String
    public var text: String

    public init(_ text: String) {
        trust = "untrusted"
        self.text = text
    }
}

public struct Signature: Codable, Sendable, Equatable {
    public enum ThrowsKind: String, Codable, Sendable { case none, `throws`, `rethrows`, typed }

    public var name: String
    /// The declaration without its body, whitespace and comments collapsed.
    public var text: String
    public var parameters: [Parameter]
    /// Swift return type as written. nil means `Void`.
    public var returnType: String?
    public var isAsync: Bool
    public var throwsKind: ThrowsKind
    public var thrownType: String?
    public var genericParameters: [GenericParameter]
    public var whereClause: String?
    /// Attributes as written, for example `@MainActor`, `@available(macOS 15, *)`, `@discardableResult`.
    public var attributes: [String]
    /// Explicit access modifier, or "internal".
    public var accessLevel: String
    /// Access after applying enclosing declarations (`private extension` makes members fileprivate).
    public var effectiveAccessLevel: String
    public var isStatic: Bool
    public var isMutating: Bool
    /// Computed properties only: true when the property also has a setter.
    public var hasSetter: Bool?
}

public struct Parameter: Codable, Sendable, Equatable {
    /// Argument label. nil when the label is `_`.
    public var label: String?
    /// Name used inside the function body.
    public var name: String
    public var type: String
    public var defaultValue: String?
    public var isVariadic: Bool
    public var isInout: Bool
    public var attributes: [String]
}

public struct GenericParameter: Codable, Sendable, Equatable {
    public var name: String
    public var constraint: String?
}

public struct AppIntentInfo: Codable, Sendable, Equatable {
    /// App Intents protocols this type adopts, for example `AppIntent`, `AudioPlaybackIntent`.
    /// Includes protocols declared in the scanned sources that refine an App Intents protocol.
    public var conformances: [String]
    public var title: String?
    public var description: String?
    /// Source expressions, kept as written.
    public var openAppWhenRun: String?
    public var authenticationPolicy: String?
    public var supportedModes: String?
    public var isDiscoverable: String?
    public var parameters: [IntentParameter]
    /// `perform()` return type as written, nil when `perform()` was not found.
    public var performReturnType: String?
    /// The `T` in `ReturnsValue<T>`, nil when the intent returns no value.
    public var returnsValueType: String?
    /// Other result protocols in the return type, for example `ProvidesDialog`, `OpensIntent`.
    public var resultTraits: [String]
    /// The sentence of `parameterSummary`, with each parameter as `{name}`, for example
    /// `File {name} under {tag}`. nil when the intent has none or it is built conditionally.
    public var summary: String? = nil
}

public struct IntentParameter: Codable, Sendable, Equatable {
    public var name: String
    public var type: String
    public var title: String?
    public var description: String?
    public var isOptional: Bool
    public var defaultValue: String?
    /// `optionsProvider:` as written, such as `ColorOptions()`: the type that lists the values
    /// the app offers for this parameter.
    public var optionsProvider: String? = nil
    /// The bounds of `inclusiveRange:` when both are number literals.
    public var minimum: Double? = nil
    public var maximum: Double? = nil
}

public struct Binding: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case bindable, notBindable }

    public var status: Status
    /// The JSON inputs a generated tool would accept.
    public var inputs: [BoundInput]
    /// Parameters with a default value whose type cannot be mapped. They are left out and the
    /// Swift default is used.
    public var omittedParameters: [String]
    /// nil when the output cannot be mapped (see `issues`).
    public var output: ErgonType?
    public var receiver: Receiver
    /// Empty when `status == .bindable`.
    public var issues: [BindingIssue]
}

public struct BoundInput: Codable, Sendable, Equatable {
    /// JSON property name: the parameter name used inside the function (`project` in `on project: String`).
    public var name: String
    /// Swift argument label, nil for `_`.
    public var swiftLabel: String?
    public var type: ErgonType
    public var required: Bool
    /// True for an App Entity whose query is an `EntityStringQuery`: the system can find it
    /// by typed text as well as by id.
    public var textSearch: Bool? = nil
}

public struct Receiver: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case none, `static`, instance }

    public enum Strategy: String, Codable, Sendable {
        /// Call a static member on the type.
        case staticMember
        /// App Intents are created with their `init()` and parameters are assigned.
        case intentInit
        /// `self` is passed as an extra input named `self` and decoded from JSON.
        case valueInput
        /// A static func or static computed property on the type that returns the type and needs no
        /// arguments, named in `factory` (for example `Timesheet.load()` or `Store.current`).
        case staticFactory
        /// The type has `init()` (explicit, defaulted, or synthesized).
        case defaultInit
        /// The type has a static singleton, named in `instanceName`.
        case sharedInstance
        /// The type is a live app object, such as a document or a view. `ergon add --receiver`
        /// binds it to the instance the user is working in, found again on every call.
        case liveObject
    }

    public var kind: Kind
    /// Enclosing type as written (extension target or type name).
    public var type: String?
    /// Usable ways to get a receiver, in order of preference. Empty means no receiver is known.
    public var strategies: [Strategy]
    public var instanceName: String?
    /// Present with `valueInput`.
    public var valueType: ErgonType?
    /// Present with `staticFactory`.
    public var factory: FactoryCall?
    /// Present with `liveObject`: the framework class it descends from, such as `NSDocument`.
    public var liveBase: String?
    /// A warning about the chosen strategy, for example that `defaultInit` makes a fresh object.
    public var caveat: String?
    /// True when the receiver is an actor, so an instance member is reached with `await`.
    public var isActor: Bool?
    /// Present with `defaultInit` when the `init()` is `async` or `throws`.
    public var initializer: FactoryCall?
}

/// A static member that produces a receiver: `Type.name()` when `isFunction`, else `Type.name`.
public struct FactoryCall: Codable, Sendable, Equatable {
    public var name: String
    public var isFunction: Bool
    public var isAsync: Bool
    public var isThrowing: Bool
    public var isMainActor: Bool
}

public struct BindingIssue: Codable, Sendable, Equatable {
    public enum Code: String, Codable, Sendable, CaseIterable {
        case privateAccess
        case unavailable
        case inoutParameter
        case closureParameter
        case variadicParameter
        case genericParameter
        case opaqueOrExistentialType
        case tupleType
        case metatype
        case unsupportedType
        case notCodable
        case enumWithoutRawValue
        case ambiguousType
        case needsReceiver
        case genericReceiver
        case protocolExtensionReceiver
        case mutatingMember
        case intentWithoutPerform
        case configurationIntent
        case crossModuleAccess
        /// The type writes its own `init(from:)`, so its JSON shape cannot be read from source.
        case customDecoding
        /// The system calls it: a lifecycle override, a delegate or data source method, or a
        /// notification, timer, event or AppleScript handler. Not something a person asks for.
        case systemCallback
        /// An action method whose parameter is the control that sent it.
        case actionSender
    }

    public var code: Code
    /// What the issue is about: `parameter x`, `return type`, `receiver`, `declaration`.
    public var subject: String
    public var message: String
    public var fix: String
    /// Swift to paste that makes the candidate bindable, when the fix can be written from the
    /// signature alone. `<#...#>` marks the one spot the developer fills in.
    public var suggestion: String? = nil
}

public struct EffectHint: Codable, Sendable, Equatable, Hashable {
    public enum Code: String, Codable, Sendable {
        case mutating
        case returnsNothing
        case intentReturnsNoValue
        case nameSuggestsWrite
        case fileSystemWrite
        case userDefaultsWrite
        case network
        case opensOrLaunches
        case processLaunch
        case pasteboardWrite
        case persistenceWrite
        case registersUndo
        case postsNotification
        case keychainWrite
        case terminates
        case assignsState
        case opensApp
        case requiresAuthentication
        case destructiveIntentProtocol
        /// Reads or changes other apps' windows and controls through Accessibility.
        case accessibility
        /// Shows, moves or closes a window, panel, alert or menu.
        case presentsUI
        /// Asks the user for access, which shows a system prompt.
        case requestsPermission
        /// Sends keyboard or mouse events to the system.
        case postsEvents
        /// Touches the running app, other apps, the window server, hardware or a system service.
        /// Evidence that the effect is not known, not that there is one.
        case systemService
        /// Calls something for what it does (the result is not used) and scan cannot see what.
        case callsForEffect
    }

    public var code: Code
    /// The source text that triggered the hint.
    public var evidence: String
    public var line: Int?
}

public struct LimitNote: Codable, Sendable, Equatable {
    public enum Code: String, Codable, Sendable {
        case excludedDirectory
        case hiddenEntrySkipped
        case symlinkSkipped
        case hardLinkSkipped
        case fileTooLarge
        case fileCountCapped
        case depthCapped
        case notUTF8
        case unreadable
        case generatedFileSkipped
        case testsExcluded
        case packageManifestSkipped
        case declarationsSkipped
        case docCommentTruncated
        /// Objective-C source files, which are not read: Ergon binds Swift declarations.
        case objectiveCSource
    }

    public var code: Code
    public var path: String?
    public var count: Int?
    public var detail: String
}

/// A JSON-facing type. Encoded as an object with a `kind` discriminator:
/// `string` (optional `format`: date-time, uri, uuid, decimal, base64), `boolean`, `integer`,
/// `number`, `array` (`items`), `map` (string keys, `values`), `optional` (`wrapped`),
/// `enum` (`name`, `rawType`, `cases`), `object` (`name`, `properties`), `entity` (`name`,
/// an App Entity passed by identifier), `ref` (`name`, a recursive reference to an object
/// already being described), `void`. Scalars carry the Swift type in `swift`.
public indirect enum ErgonType: Sendable, Equatable, Hashable {
    case string(swift: String, format: String?)
    case boolean
    case integer(swift: String)
    case number(swift: String)
    case array(ErgonType)
    case map(ErgonType)
    case optional(ErgonType)
    case enumeration(name: String, rawType: String, cases: [EnumCaseValue])
    case object(name: String, properties: [ObjectProperty])
    /// Passed by identifier. `properties` lists the stored properties that map, for results.
    case entity(name: String, properties: [ObjectProperty])
    case reference(name: String)
    case void
}

public struct EnumCaseValue: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var rawValue: String
}

public struct ObjectProperty: Codable, Sendable, Equatable, Hashable {
    /// The JSON key: the `CodingKeys` raw value when the type declares one, else the Swift name.
    public var name: String
    public var type: ErgonType
    /// The Swift property name, when `CodingKeys` gives it a different JSON key.
    public var swiftName: String?

    public init(name: String, type: ErgonType, swiftName: String? = nil) {
        self.name = name
        self.type = type
        self.swiftName = swiftName
    }
}

extension ErgonType: Codable {
    private enum Keys: String, CodingKey { case kind, swift, format, items, values, wrapped, name, rawType, cases, properties }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case let .string(swift, format):
            try c.encode("string", forKey: .kind)
            try c.encode(swift, forKey: .swift)
            try c.encodeIfPresent(format, forKey: .format)
        case .boolean:
            try c.encode("boolean", forKey: .kind)
        case let .integer(swift):
            try c.encode("integer", forKey: .kind)
            try c.encode(swift, forKey: .swift)
        case let .number(swift):
            try c.encode("number", forKey: .kind)
            try c.encode(swift, forKey: .swift)
        case let .array(items):
            try c.encode("array", forKey: .kind)
            try c.encode(items, forKey: .items)
        case let .map(values):
            try c.encode("map", forKey: .kind)
            try c.encode(values, forKey: .values)
        case let .optional(wrapped):
            try c.encode("optional", forKey: .kind)
            try c.encode(wrapped, forKey: .wrapped)
        case let .enumeration(name, rawType, cases):
            try c.encode("enum", forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(rawType, forKey: .rawType)
            try c.encode(cases, forKey: .cases)
        case let .object(name, properties):
            try c.encode("object", forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(properties, forKey: .properties)
        case let .entity(name, properties):
            try c.encode("entity", forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(properties, forKey: .properties)
        case let .reference(name):
            try c.encode("ref", forKey: .kind)
            try c.encode(name, forKey: .name)
        case .void:
            try c.encode("void", forKey: .kind)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "string": self = .string(swift: try c.decode(String.self, forKey: .swift), format: try c.decodeIfPresent(String.self, forKey: .format))
        case "boolean": self = .boolean
        case "integer": self = .integer(swift: try c.decode(String.self, forKey: .swift))
        case "number": self = .number(swift: try c.decode(String.self, forKey: .swift))
        case "array": self = .array(try c.decode(ErgonType.self, forKey: .items))
        case "map": self = .map(try c.decode(ErgonType.self, forKey: .values))
        case "optional": self = .optional(try c.decode(ErgonType.self, forKey: .wrapped))
        case "enum":
            self = .enumeration(name: try c.decode(String.self, forKey: .name),
                                rawType: try c.decode(String.self, forKey: .rawType),
                                cases: try c.decode([EnumCaseValue].self, forKey: .cases))
        case "object":
            self = .object(name: try c.decode(String.self, forKey: .name),
                           properties: try c.decode([ObjectProperty].self, forKey: .properties))
        case "entity":
            self = .entity(name: try c.decode(String.self, forKey: .name),
                           properties: try c.decodeIfPresent([ObjectProperty].self, forKey: .properties) ?? [])
        case "ref": self = .reference(name: try c.decode(String.self, forKey: .name))
        case "void": self = .void
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown ErgonType kind \(kind)")
        }
    }

    /// Short human form for tables, for example `[string]`, `integer?`, `enum Mode`.
    public var shortDescription: String {
        switch self {
        case let .string(_, format): return format.map { "string(\($0))" } ?? "string"
        case .boolean: return "boolean"
        case .integer: return "integer"
        case .number: return "number"
        case let .array(items): return "[\(items.shortDescription)]"
        case let .map(values): return "[string: \(values.shortDescription)]"
        case let .optional(wrapped): return "\(wrapped.shortDescription)?"
        case let .enumeration(name, _, _): return "enum \(name)"
        case let .object(name, _): return "object \(name)"
        case let .entity(name, _): return "entity \(name)"
        case let .reference(name): return "ref \(name)"
        case .void: return "void"
        }
    }
}
