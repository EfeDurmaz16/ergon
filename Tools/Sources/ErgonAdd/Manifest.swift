import CryptoKit
import ErgonScan
import ErgonVerify
import Foundation

/// `ergon.json` at the project root. It is the committed selection: generated code is a pure
/// function of this file and the current scan.
public struct ErgonManifest: Codable, Sendable, Equatable {
    public static let fileName = "ergon.json"
    public static let currentVersion = 1

    public var version: Int
    /// Name used for the MCP server and the receipt folder.
    public var app: String
    /// The entry name in client configs (Codex `[mcp_servers.<name>]`, Claude Desktop
    /// `mcpServers.<name>`). Always `clientConfigName(app)`; recorded so the file shows it.
    public var clientName: String?
    public var target: TargetInfo
    public var ergon: Dependency
    /// How the app starts. Recorded at the first `ergon add` so later runs do not depend on
    /// finding `@main` again after it was moved.
    public var entry: EntryInfo?
    /// Sorted by name.
    public var actions: [Action]
    /// A sentence or two on what the app is, set with `--about`. When present, the generated
    /// server calls pass it as `about:`, which turns on the `ergon://<app>/about` resource.
    public var about: String?
    /// How many calls a client may make, when the app wants other numbers than the standard
    /// ones (60 reads at once then 600 a minute; 5 writes at once then 30 a minute). A side left
    /// out keeps the standard. Set with `--call-limits`; passed to every generated server call.
    public var callLimits: CallLimits? = nil

    public struct CallLimits: Codable, Sendable, Equatable {
        public struct Rate: Codable, Sendable, Equatable {
            public var burst: Int
            public var perMinute: Int
        }
        public var reads: Rate?
        public var writes: Rate?

        /// "reads 60 at once then 600 a minute, writes 5 at once then 30 a minute", with the
        /// standard numbers for a side that is not set.
        public static func described(_ limits: CallLimits?) -> String {
            let reads = limits?.reads ?? Rate(burst: 60, perMinute: 600)
            let writes = limits?.writes ?? Rate(burst: 5, perMinute: 30)
            return "reads \(reads.burst) at once then \(reads.perMinute) a minute, writes \(writes.burst) at once then \(writes.perMinute) a minute"
        }
    }

    public struct TargetInfo: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case swiftpm, xcode }
        public var kind: Kind
        /// SwiftPM target name, or the Xcode app target ergon edits. nil for Xcode folders.
        public var name: String?
        /// Folder that receives generated files, relative to the project root.
        public var path: String
        /// For an Xcode app: the `.xcodeproj`, relative to the project root, that `ergon add` edits.
        /// nil for SwiftPM, and for Xcode folders added before ergon edited projects (manual step).
        public var project: String?
        /// For an Xcode app target: its executable name (`PRODUCT_NAME`). `name` is the target.
        public var product: String?
        /// ergon added the target's Frameworks phase, so `remove` takes it out again. nil otherwise.
        public var addedFrameworksPhase: Bool?
        /// For an Xcode app target: the shared scheme `--scheme` picked. nil: the one named after
        /// the target, or the only one that runs it.
        public var scheme: String?
        /// For an Xcode app target: the build configuration `--configuration` picked. nil: Debug.
        public var configuration: String?
        /// For a Swift package: what `ergon add` wrote in Package.swift besides its two elements,
        /// so `remove --all` takes exactly that back out: "package-comma", "product-comma" (a comma
        /// after the element before its own), "package-argument", "product-argument" (a whole
        /// `dependencies:`). Empty when none; nil for a project added before this was recorded.
        public var addedCommas: [String]?
        /// For an Xcode app target: extra xcodebuild arguments for every Ergon build (ergon build,
        /// the line doctor and CI print), such as a "SETTING=value" override. Written by hand;
        /// ergon add keeps it. The trust flags (-skipPackagePluginValidation, -skipMacroValidation)
        /// are refused here: they come from `ergon build --trust-plugins` / `--trust-macros`.
        public var xcodebuildArguments: [String]?

        /// The SwiftPM module the generated code lives in. Xcode targets are not compared by module.
        var module: String? { kind == .swiftpm ? name : nil }

        public init(kind: Kind, name: String?, path: String, project: String? = nil, product: String? = nil) {
            self.kind = kind
            self.name = name
            self.path = path
            self.project = project
            self.product = product
        }
    }

    public struct Dependency: Codable, Sendable, Equatable {
        /// Local checkout of the ergon package, used while there is no release tag.
        public var path: String?
        public var url: String?
        public var from: String?
        /// A branch of `url` to follow in place of a version, for the time before a release is tagged.
        public var branch: String?

        /// The name a local checkout is declared under: `.package(name: "ergon", path: ...)`.
        /// SwiftPM's identity for a path dependency is the folder name, lowercased, so a checkout
        /// at /tmp/ergon-clients has identity `ergon-clients`. The `name:` label lets
        /// `.product(package: "ergon")` resolve whatever the folder is called.
        public static let localName = "ergon"

        /// The `package:` argument of `.product(name: "ErgonMCP", package: ...)`.
        public var identity: String {
            if path != nil { return Self.localName }
            let source = url ?? Self.localName
            var last = (source as NSString).lastPathComponent
            if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
            return last.lowercased()
        }
    }

    public struct EntryInfo: Codable, Sendable, Equatable {
        public enum Style: String, Codable, Sendable {
            /// `@main` moved from `appType` to the generated `ErgonEntry`.
            case attribute
            /// A call inserted as the first statement of `main.swift`.
            case mainSwift
        }
        public var style: Style
        /// The type that had `@main`, for `attribute`.
        public var appType: String?
        /// File that was edited, relative to the project root.
        public var file: String
        /// The entry attribute the app had when it was not `@main`, such as `NSApplicationMain`. It is
        /// put back when the last action is removed. nil means `@main`.
        public var attribute: String?

        public init(style: Style, appType: String?, file: String, attribute: String? = nil) {
            self.style = style
            self.appType = appType
            self.file = file
            self.attribute = attribute
        }
    }

    public struct Action: Codable, Sendable, Equatable {
        public enum Effect: String, Codable, Sendable { case read, write }
        /// Candidate id from `ergon scan`.
        public var id: String
        /// MCP tool name.
        public var name: String
        public var effect: Effect
        public var description: String
        /// Hash of the candidate's signature and binding when it was added. A change means the
        /// function changed and the developer must confirm it again with `ergon add`.
        public var snapshot: String
        /// A known input and its expected result, used by `ergon verify`.
        public var verify: VerifyExample?
        /// Static bounds per input, keyed by the input's JSON name. Advertised in the tool's
        /// `inputSchema` and enforced before the app's code runs.
        public var limits: [String: Limit]?
        /// The generated code calls the app's `ErgonCheck<Tool>` conformance, when there is one,
        /// before the action runs.
        public var check: Bool?
        /// A write's approval sheet uses the app's `ErgonPreview<Tool>` conformance, when there is
        /// one, instead of the tool name and arguments.
        public var preview: Bool?
        /// How a member of a live app object, such as a document or a text view, finds the
        /// instance to run on. Needed when that is the candidate's only receiver.
        public var receiver: LiveReceiver?
        /// What a write is pinned to between the approval prompt and the run.
        public var context: Context?
        /// The approval sheet of a write on a live object shows what it would change: the lines
        /// it would remove and add. Generated code tries the action without letting it write.
        public var showChanges: Bool?
        /// A pinned write also gets a read, `<name>Context`: what it would act on right now, as a
        /// bounded excerpt and a reference the write takes back as its `context` argument.
        public var readContext: Bool?
        /// The tool answers from what the running app holds in memory (a global, a shared
        /// object, the app delegate), so it is served only by the running app: with the app
        /// closed the call fails with `app_not_running` instead of running on a second copy in
        /// the `mcp` process. A tool with a `receiver` needs the app without saying so.
        public var needsApp: Bool?
        public var needsRunningApp: Bool { needsApp == true || receiver != nil }

        public enum LiveReceiver: String, Codable, Sendable {
            /// Ergon finds the front document, window or focused view on each call.
            case current
            /// The app's `ErgonReceiver<Type>` conformance finds it.
            case hook
            /// The action is a menu command: it is sent the way its menu item sends it, to the
            /// front window's responder chain, and refused while the menu item is disabled.
            case menu
        }

        public enum Context: String, Codable, Sendable {
            /// The receiver's document, text and selection. If any changed after the prompt was
            /// shown, the write is refused with `context_changed`.
            case selection
        }

        /// A write that also needs Touch ID or the account password after the app's prompt.
        public var strong: Bool?
        /// Effect hint codes the developer saw on this read and accepted with `--accept-effect`,
        /// sorted. A hint outside this list means the function gained a side effect since.
        public var acceptedEffects: [String]?
        /// Something a person might type that this tool should be chosen for, such as "How
        /// many hours did I log on Acme?". Used by `ergon verify --selection`.
        public var prompt: String?
        /// When the same write call counts as a duplicate. Absent means the 10 minute window.
        public var repeats: Repeats?
        /// True when `ergon add` chose `repeatable` because the write takes no arguments, and the
        /// developer has not chosen a rule. Absent once they pass one.
        public var repeatsInferred: Bool?

        public enum Repeats: String, Codable, Sendable {
            /// The same arguments never run twice.
            case exactlyOnce
            /// Never a duplicate: every approved call runs.
            case repeatable
        }

        public init(id: String, name: String, effect: Effect, description: String, snapshot: String,
                    verify: VerifyExample? = nil, limits: [String: Limit]? = nil, check: Bool? = nil, preview: Bool? = nil,
                    receiver: LiveReceiver? = nil, context: Context? = nil,
                    strong: Bool? = nil, repeats: Repeats? = nil, showChanges: Bool? = nil, readContext: Bool? = nil,
                    acceptedEffects: [String]? = nil, prompt: String? = nil, repeatsInferred: Bool? = nil, needsApp: Bool? = nil) {
            self.prompt = prompt
            self.repeatsInferred = repeatsInferred
            self.needsApp = needsApp
            self.showChanges = showChanges
            self.readContext = readContext
            self.acceptedEffects = acceptedEffects
            self.receiver = receiver
            self.context = context
            self.id = id
            self.name = name
            self.effect = effect
            self.description = description
            self.snapshot = snapshot
            self.verify = verify
            self.limits = limits
            self.check = check
            self.preview = preview
            self.strong = strong
            self.repeats = repeats
        }
    }

    /// Bounds for one input, named like the JSON Schema keywords they become.
    public struct Limit: Codable, Sendable, Equatable {
        public var minimum: Double?
        public var maximum: Double?
        public var minLength: Int?
        public var maxLength: Int?
        public var maxItems: Int?
        /// Allowed string values, written as `enum`.
        public var allowed: [String]?

        enum CodingKeys: String, CodingKey {
            case minimum, maximum, minLength, maxLength, maxItems
            case allowed = "enum"
        }

        public init(minimum: Double? = nil, maximum: Double? = nil, minLength: Int? = nil, maxLength: Int? = nil,
                    maxItems: Int? = nil, allowed: [String]? = nil) {
            self.minimum = minimum
            self.maximum = maximum
            self.minLength = minLength
            self.maxLength = maxLength
            self.maxItems = maxItems
            self.allowed = allowed
        }
    }

    public struct VerifyExample: Codable, Sendable, Equatable {
        public var arguments: JSON
        public var expected: JSON
        public init(arguments: JSON, expected: JSON) {
            self.arguments = arguments
            self.expected = expected
        }
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self) + "\n"
    }

    public static func decode(_ text: String) throws -> ErgonManifest {
        var manifest = try JSONDecoder().decode(ErgonManifest.self, from: Data(text.utf8))
        guard manifest.version == currentVersion else {
            throw AddError("ergon.json has version \(manifest.version); this ergon reads version \(currentVersion).")
        }
        // The configuration and the product name become folders of the path that doctor, verify,
        // call and init run: one name each, never a way out of the build folder.
        for (key, value) in [("configuration", manifest.target.configuration), ("product", manifest.target.product)] {
            guard let value else { continue }
            guard isPlainName(value) else {
                throw AddError("ergon.json's target \(key) is \(value.debugDescription). It must be one name, with no / and not . or ..; run ergon add again to record it.")
            }
        }
        // Generated files are written into target.path, and remove --all reads every file there.
        let components = manifest.target.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !manifest.target.path.hasPrefix("/"), !manifest.target.path.hasPrefix("~"), !components.contains(".."),
              !manifest.target.path.contains("\u{0}") else {
            throw AddError("ergon.json's target path is \(manifest.target.path.debugDescription). It must be a folder inside the project, relative to it, with no ..; run ergon add again to record it.")
        }
        // One rule, never a hand-picked value: older files gain the field, edited ones are reset.
        manifest.clientName = clientConfigName(manifest.app)
        return manifest
    }

    /// One file or folder name: not empty, not `.` or `..`, and no `/` or NUL in it.
    static func isPlainName(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".." && !text.contains("/") && !text.contains("\u{0}")
    }

    /// The folder `MCPServer.serveIfRequested` writes receipts to by default. Mirrors
    /// `MCPServer.receiptsURL` in ErgonMCP.
    public var receiptsFolder: String {
        let safe = app.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "~/Library/Application Support/\(safe.isEmpty ? "App" : safe)/Ergon"
    }
}

/// The client config entry name for an app: its name in kebab case, such as `notes-demo` for
/// `NotesDemo` or `Notes Demo`. Same fold as `resolveApp` in Connect/examples/clients/apps.ts
/// (lowercase, runs of other characters become `-`), after splitting camel case into words, and
/// the same limit: a letter or digit first, at most 32 of `a-z 0-9 _ -`.
public func clientConfigName(_ app: String) -> String {
    let characters = Array(app)
    var spaced = ""
    for (index, character) in characters.enumerated() {
        if character.isUppercase, index > 0 {
            let previous = characters[index - 1]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if previous.isLowercase || previous.isNumber || (previous.isUppercase && next?.isLowercase == true) {
                spaced.append("-")
            }
        }
        spaced.append(character)
    }
    var folded = ""
    for scalar in spaced.lowercased().unicodeScalars {
        let allowed = (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "_" || scalar == "-"
        if allowed { folded.unicodeScalars.append(scalar) }
        else if !folded.hasSuffix("-") { folded.append("-") }
    }
    var name = String(folded.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-").prefix(32))
    while name.hasSuffix("-") { name.removeLast() }
    while let first = name.first, first == "_" { name.removeFirst() }
    return name.isEmpty ? "app" : name
}

public struct AddError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Hash of what a binding depends on: kind, name, signature, and assessment. Line numbers, doc
/// comments, and hints are left out so moving or documenting a function does not invalidate it.
public func candidateSnapshot(_ candidate: Candidate) -> String {
    struct Snapshot: Encodable {
        var kind: Candidate.Kind
        var qualifiedName: String
        var signature: Signature
        var appIntent: AppIntentInfo?
        var binding: Binding
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(Snapshot(kind: candidate.kind, qualifiedName: candidate.qualifiedName,
                                             signature: candidate.signature, appIntent: candidate.appIntent,
                                             binding: candidate.binding))) ?? Data()
    return "sha256:" + sha256(String(decoding: data, as: UTF8.self))
}
