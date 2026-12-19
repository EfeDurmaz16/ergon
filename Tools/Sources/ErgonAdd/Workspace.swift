import ErgonScan
import Foundation

/// One file change, shown as a diff before anything is written.
public struct FileChange: Sendable, Equatable {
    /// Relative to the project root.
    public var path: String
    public var old: String?
    public var new: String?
    /// Why a developer-authored file is touched, printed above its diff.
    public var note: String?

    public var diff: String { unifiedDiff(old: old, new: new, path: path) }
}

public struct AddRequest: Sendable {
    public var candidateID: String
    public var name: String?
    public var effect: ErgonManifest.Action.Effect?
    public var description: String?
    public var target: String?
    /// `--scheme` and `--configuration` for an Xcode app target.
    public var scheme: String?
    public var configuration: String?
    public var ergonPath: String?
    public var ergonURL: String?
    public var ergonFrom: String?
    /// A branch of `ergonURL` to follow until a release is tagged. Wins over `ergonFrom`.
    public var ergonBranch: String?
    public var example: ErgonManifest.VerifyExample?
    /// `--limit` values in the order given, each `input=spec`. A later one for the same input wins.
    public var limits: [String]
    /// `--check` (true), `--no-check` (false), or neither (keep what ergon.json has).
    public var check: Bool?
    /// `--preview` (true), `--no-preview` (false), or neither.
    public var preview: Bool?
    /// `--receiver current|hook|none`, or nil to keep what ergon.json has.
    public var receiver: String?
    /// `--context selection|none`, or nil to keep what ergon.json has.
    public var context: String?
    /// `--strong` (true), `--no-strong` (false), or neither.
    public var strong: Bool?
    /// `--show-changes` (true), `--no-show-changes` (false), or neither.
    public var showChanges: Bool?
    public var readContext: Bool?
    /// `--needs-app` (true), `--no-needs-app` (false), or neither.
    public var needsApp: Bool?
    /// `--exactly-once`, `--repeatable`, `--window`, or none of them (keep what ergon.json has).
    public var repeats: RepeatRule?
    /// `--accept-effect`: add a read although the scan found signs that it changes something.
    public var acceptEffect = false
    /// `--about <text>`: what the app is, for the about resource. Empty removes it. nil keeps
    /// what ergon.json has.
    public var about: String?
    /// `--call-limits`: see ``Workspace/callLimits(_:existing:)``. nil keeps what ergon.json has.
    public var callLimits: String?
    /// `--prompt`: something a person might type that this tool should be chosen for.
    public var prompt: String? = nil

    public enum RepeatRule: Sendable {
        /// The default: the same call within 10 minutes of a success is a duplicate.
        case window
        case exactlyOnce
        case repeatable
    }

    public init(candidateID: String, name: String? = nil, effect: ErgonManifest.Action.Effect? = nil,
                description: String? = nil, target: String? = nil, ergonPath: String? = nil,
                ergonURL: String? = nil, ergonFrom: String? = nil, ergonBranch: String? = nil, example: ErgonManifest.VerifyExample? = nil,
                limits: [String] = [], check: Bool? = nil, preview: Bool? = nil, strong: Bool? = nil,
                repeats: RepeatRule? = nil, receiver: String? = nil, context: String? = nil, showChanges: Bool? = nil,
                readContext: Bool? = nil, callLimits: String? = nil) {
        self.callLimits = callLimits
        self.showChanges = showChanges
        self.readContext = readContext
        self.receiver = receiver
        self.context = context
        self.strong = strong
        self.repeats = repeats
        self.example = example
        self.limits = limits
        self.check = check
        self.preview = preview
        self.candidateID = candidateID
        self.name = name
        self.effect = effect
        self.description = description
        self.target = target
        self.ergonPath = ergonPath
        self.ergonURL = ergonURL
        self.ergonFrom = ergonFrom
        self.ergonBranch = ergonBranch
    }
}

/// A project on disk: reads it, plans changes as a pure function of ergon.json and the scan, and
/// writes only inside the target folder, ergon.json, and Package.swift.
public struct Workspace {
    public static let actionsFile = "ErgonActions.generated.swift"
    public static let entryFile = "ErgonEntry.generated.swift"

    public let root: String
    /// The `.xcodeproj` named by `--project path/App.xcodeproj`. The root is then its folder.
    let projectHint: String?

    /// `root` is the folder that holds ergon.json, or an `.xcodeproj`, whose folder is then the root.
    public init(root: String) throws {
        guard let resolved = realpath(root, nil) else { throw AddError("No such folder: \(root)") }
        let path = String(cString: resolved)
        free(resolved)
        if path.hasSuffix(".xcodeproj") {
            self.root = (path as NSString).deletingLastPathComponent
            projectHint = (path as NSString).lastPathComponent
        } else {
            self.root = Self.manifestFolder(path)
            projectHint = nil
        }
    }

    /// `folder`, or the one folder below it that holds the only ergon.json there: where
    /// `--project path/App.xcodeproj` put it. Only for a folder that is no project itself.
    static func manifestFolder(_ folder: String) -> String {
        let manager = FileManager.default
        let items = (try? manager.contentsOfDirectory(atPath: folder)) ?? []
        guard !items.contains(ErgonManifest.fileName), !items.contains("Package.swift"),
              !items.contains(where: { $0.hasSuffix(".xcodeproj") }) else { return folder }
        let found = items.sorted().filter { !$0.hasPrefix(".") && manager.fileExists(atPath: folder + "/" + $0 + "/" + ErgonManifest.fileName) }
        return found.count == 1 ? folder + "/" + found[0] : folder
    }

    var isSwiftPM: Bool { FileManager.default.fileExists(atPath: root + "/Package.swift") }

    func read(_ relative: String) -> String? {
        let path = root + "/" + relative
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    public func loadManifest() throws -> ErgonManifest? {
        guard let text = read(ErgonManifest.fileName) else { return nil }
        return try ErgonManifest.decode(text)
    }

    // MARK: New manifest

    /// SwiftPM refuses a dependency whose platforms are newer than the package's, after `ergon add`
    /// has edited it. Say so before anything is written.
    func checkPackagePlatform(_ package: String) throws {
        let pattern = #"\.macOS\(\s*(?:\.v([0-9_]+)|"([0-9.]+)")\s*\)"#
        guard let match = package.range(of: pattern, options: .regularExpression) else {
            throw AddError("Package.swift declares no macOS platform, so SwiftPM builds for macOS 10.13, and ErgonMCP needs macOS \(Self.minimumMacOS). Add `platforms: [.macOS(.v\(Self.minimumMacOS.split(separator: ".")[0]))]` to Package.swift, then run ergon add again.")
        }
        let text = String(package[match])
        let version = text.replacingOccurrences(of: #"[^0-9._]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: ".").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if versionLess(version, Self.minimumMacOS) {
            throw AddError("Package.swift declares macOS \(version) (\(text)), and ErgonMCP needs macOS \(Self.minimumMacOS). Raise the platform in Package.swift, then run ergon add again.")
        }
    }

    func newManifest(_ request: AddRequest) throws -> ErgonManifest {
        guard request.ergonPath != nil || request.ergonURL != nil else {
            throw AddError("The first `ergon add` needs --ergon-path <local ergon checkout> (or --ergon-url with --ergon-branch, or with --ergon-from once a release is tagged).")
        }
        if request.ergonPath != nil, request.ergonURL != nil || request.ergonBranch != nil || request.ergonFrom != nil {
            throw AddError("--ergon-path is a local checkout. It cannot be combined with --ergon-url, --ergon-from or --ergon-branch.")
        }
        if request.ergonBranch != nil, request.ergonFrom != nil { throw AddError("Pass --ergon-from <version> or --ergon-branch <name>, not both.") }
        if request.ergonBranch != nil, request.ergonURL == nil { throw AddError("--ergon-branch needs --ergon-url <repository>.") }
        var dependency = request.ergonURL.map { ErgonManifest.Dependency.remote(url: $0, from: request.ergonFrom, branch: request.ergonBranch) }
            ?? .local(path: "")
        if let path = request.ergonPath {
            guard let resolved = realpath(path, nil) else { throw AddError("No such folder: \(path)") }
            dependency.path = String(cString: resolved)
            free(resolved)
            guard FileManager.default.fileExists(atPath: dependency.path! + "/Sources/ErgonMCP") else {
                throw AddError("\(dependency.path!) does not look like an ergon checkout (no Sources/ErgonMCP).")
            }
            // A relative path stays relative, now to the package: that is what Package.swift
            // reads and what still works after the folder that holds both is moved or cloned.
            // An Xcode project file needs the absolute path to work its own relative one out.
            if !path.hasPrefix("/"), isSwiftPM { dependency.path = relative(dependency.path!, to: root) }
        }

        let target: ErgonManifest.TargetInfo
        if isSwiftPM {
            try checkPackagePlatform(read("Package.swift") ?? "")
            let targets = packageTargets(read("Package.swift") ?? "").filter { $0.kind == "executableTarget" || $0.kind == "target" }
            let chosen: PackageTarget
            if let name = request.target {
                guard let match = targets.first(where: { $0.name == name }) else {
                    throw AddError("Package.swift declares no target named \(name). Targets: \(targets.map(\.name).joined(separator: ", "))")
                }
                chosen = match
            } else {
                let executables = targets.filter { $0.kind == "executableTarget" }
                guard executables.count == 1 else {
                    throw AddError("Pass --target <name>. Executable targets: \(executables.map(\.name).joined(separator: ", "))")
                }
                chosen = executables[0]
            }
            target = .init(kind: .swiftpm, name: chosen.name, path: chosen.path ?? "Sources/\(chosen.name)")
        } else if let project = try xcodeProject() {
            return try newXcodeManifest(request, project: project, dependency: dependency)
        } else {
            guard let folder = request.target else {
                throw AddError("This is neither a SwiftPM package nor a folder with an .xcodeproj. Pass --target <folder of the app's sources>, for example --target MyApp.")
            }
            target = .init(kind: .xcode, name: nil, path: folder.hasSuffix("/") ? String(folder.dropLast()) : folder)
        }
        try checkInside(target.path)
        let app = target.name ?? (target.path as NSString).lastPathComponent
        var manifest = ErgonManifest(version: ErgonManifest.currentVersion, app: app, clientName: clientConfigName(app),
                                     target: target, ergon: dependency, entry: nil, actions: [])
        manifest.entry = try findEntry(manifest)
        return manifest
    }

    /// The `@main` type or `main.swift` of the target.
    func findEntry(_ manifest: ErgonManifest) throws -> ErgonManifest.EntryInfo {
        let files = swiftFiles(in: manifest.target.path)
        for file in files where file.hasSuffix("/main.swift") || file == "main.swift" {
            return .init(style: .mainSwift, appType: nil, file: file)
        }
        for file in files {
            guard let text = read(file), stampState(text) == .foreign, let type = mainType(in: text) else { continue }
            let attribute = mainAttribute(in: text)
            return .init(style: .attribute, appType: type, file: file, attribute: attribute == "main" ? nil : attribute)
        }
        throw AddError("No @main, @NSApplicationMain or @UIApplicationMain type, and no main.swift, found in \(manifest.target.path).")
    }

    func swiftFiles(in folder: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: root + "/" + folder) else { return [] }
        var files: [String] = []
        while let item = enumerator.nextObject() as? String {
            if item.hasPrefix(".") || item.contains("/.") { continue }
            if item.hasSuffix(".swift") { files.append(folder + "/" + item) }
        }
        return files.sorted()
    }

    func checkInside(_ relative: String) throws {
        let parts = relative.split(separator: "/")
        guard !relative.hasPrefix("/"), !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else {
            throw AddError("\(relative) must be a folder inside the project, without .. or a leading /.")
        }
    }

    // MARK: Scan

    public func scan(_ manifest: ErgonManifest) throws -> ScanReport {
        var report = try ErgonScanner.scan(root: root, options: ScanOptions(targetModule: manifest.target.module))
        // A menu command has no declaration to scan: its id is its place in the menu.
        let menus = manifest.actions.compactMap { MenuCommands.path(ofID: $0.id).map(MenuCommands.candidate) }
        guard manifest.target.kind == .xcode, let project = manifest.target.project else {
            report.candidates += menus
            return report
        }
        // In an Xcode project the module is the target that compiles the file, not a path guess:
        // a file of a framework target is in that framework, every other file in the app.
        let modules = xcodeLibraryModules(project)
        for index in report.candidates.indices {
            let file = report.candidates[index].file
            report.candidates[index].moduleHint = modules[file]
                ?? modules.filter { $0.key.hasSuffix("/") && file.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
        }
        report.candidates += menus
        return report
    }

    /// A declaration in a framework of the Xcode project must be public for the app to call it.
    func checkVisible(_ candidate: Candidate, _ manifest: ErgonManifest) throws {
        guard manifest.target.kind == .xcode, let project = manifest.target.project else { return }
        // A menu command is no declaration: the generated code names no symbol of the app.
        guard MenuCommands.path(ofID: candidate.id) == nil else { return }
        guard let module = candidate.moduleHint else {
            // Not in a framework: then it must be one of the app target's own files.
            guard let name = manifest.target.name, let app = try xcodeTargets(project).first(where: { $0.name == name }) else { return }
            let file = candidate.file
            let own = app.sourceFiles.contains(file) || app.synchronizedFolders.contains { file.hasPrefix($0 + "/") }
            guard !own else { return }
            throw AddError("\(file) is not compiled by the app target \(name), so the generated code cannot call \(candidate.qualifiedName). Add the file to \(name) in Xcode, or run ergon add for the target that has it.")
        }
        let app: String? = generatedModule(manifest)
        let access: String = candidate.signature.effectiveAccessLevel
        guard module != app, access != "public", access != "open" else { return }
        let target: String = manifest.target.name ?? "app"
        throw AddError("\(candidate.qualifiedName) is in the \(module) framework, and the generated code is in the app target \(target). Make it public, then run ergon add again.")
    }

    /// The module the generated files compile in: the SwiftPM target, or the Xcode app target.
    func generatedModule(_ manifest: ErgonManifest) -> String? {
        if let module = manifest.target.module { return module }
        guard manifest.target.kind == .xcode, let product = manifest.target.product else { return nil }
        return String(product.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
    }

    /// Whether the action is stored as needing the running app. A live receiver says it already.
    /// Nothing else sets it without being asked: `ergon call` and `ergon verify` run a tool in
    /// their own process, and a tool marked this way refuses there.
    func needsApp(_ request: AddRequest, effect: ErgonManifest.Action.Effect, existing: ErgonManifest.Action?, candidate: Candidate,
                  receiver: ErgonManifest.Action.LiveReceiver?) throws -> Bool? {
        if receiver != nil {
            if request.needsApp == false {
                throw AddError("A tool with --receiver runs on an object of the running app, so it always needs the app. Leave --no-needs-app out.")
            }
            return nil
        }
        if let asked = request.needsApp { return asked ? true : nil }
        if let existing { return existing.needsApp == true ? true : nil }
        // A read of what the running app holds in memory. In the `mcp` process the same code
        // would answer from a second, empty copy of that state, and nothing would look wrong.
        return effect == .read && Self.readsRunningApp(candidate) ? true : nil
    }

    /// True when scan saw the member read state that only the running app has: a global, a
    /// static, a shared object.
    public static func readsRunningApp(_ candidate: Candidate) -> Bool {
        candidate.readsLiveState?.isEmpty == false
    }

    /// The object the tool runs on, when it is one the app keeps for its whole run, such as
    /// `Player.shared`. In the `mcp` process that expression makes a second object.
    public static func appOwnedObject(_ candidate: Candidate) -> String? {
        let receiver = candidate.binding.receiver
        guard receiver.strategies.first == .sharedInstance, let type = receiver.type else { return nil }
        return "\(type).\(receiver.instanceName ?? "shared")"
    }

    // MARK: Add and remove

    /// `--call-limits reads=60/600,writes=5/30`: calls at once, then calls a minute. One side may
    /// be given alone. `standard` returns nil, which removes the app's own numbers.
    public static func callLimits(_ text: String, existing: ErgonManifest.CallLimits? = nil) throws -> ErgonManifest.CallLimits? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed == "standard" || trimmed.isEmpty { return nil }
        var limits = existing ?? ErgonManifest.CallLimits()
        for part in trimmed.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let numbers = pair.count == 2 ? pair[1].split(separator: "/").map { Int($0) } : []
            guard pair.count == 2, ["reads", "writes"].contains(pair[0]), numbers.count == 2,
                let burst = numbers[0], let perMinute = numbers[1], (1...100_000).contains(burst), (1...1_000_000).contains(perMinute)
            else {
                throw AddError("--call-limits takes reads=AT_ONCE/PER_MINUTE, writes=AT_ONCE/PER_MINUTE or both with a comma, such as reads=120/1200,writes=5/30, or the word standard. Got \(part).")
            }
            let rate = ErgonManifest.CallLimits.Rate(burst: burst, perMinute: perMinute)
            if pair[0] == "reads" { limits.reads = rate } else { limits.writes = rate }
        }
        return limits
    }

    /// The text to record for `--about`, or nil when it is empty. The server cuts and cleans
    /// the text again; refusing here tells the developer instead of cutting silently.
    public static func aboutText(_ text: String) throws -> String? {
        let trimmed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard trimmed.count <= 2000 else {
            throw AddError("--about takes at most 2000 characters, a sentence or two on what the app is. This text has \(trimmed.count).")
        }
        guard !trimmed.unicodeScalars.contains(where: { [.control, .format].contains($0.properties.generalCategory) }) else {
            throw AddError("--about must be plain text, without control or invisible format characters.")
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    public func add(_ request: AddRequest) throws -> ErgonManifest {
        try addReporting(request).manifest
    }

    /// `add`, and the description ergon proposed when the source gave too little to make one
    /// and the developer passed none. The text is in the manifest; the source is not changed.
    public func addReporting(_ request: AddRequest) throws -> (manifest: ErgonManifest, proposed: String?) {
        guard let effect = request.effect else {
            throw AddError("Say what this action does: pass --read if it only reads, or --write if it changes anything. Ergon does not guess.")
        }
        var manifest = try loadManifest() ?? newManifest(request)
        if request.scheme != nil || request.configuration != nil {
            guard manifest.target.kind == .xcode, let project = manifest.target.project, let target = manifest.target.name else {
                throw AddError("--scheme and --configuration are for an Xcode app target.")
            }
            // Later adds can change them; what is not passed stays as ergon.json has it.
            let picked = try xcodeSchemeAndConfiguration(project: project, target: target,
                                                         scheme: request.scheme ?? manifest.target.scheme,
                                                         configuration: request.configuration ?? manifest.target.configuration)
            (manifest.target.scheme, manifest.target.configuration) = picked
        }
        try checkInside(manifest.target.path)
        let report = try scan(manifest)
        let menuPath = MenuCommands.path(ofID: request.candidateID)
        if request.candidateID.hasPrefix(MenuCommands.idPrefix), menuPath == nil {
            throw AddError("A menu command is named by its titles from the menu bar down, such as \"menu:File > Export\". Run `ergon menus` to list the ones this project declares.")
        }
        if menuPath != nil, effect != .write {
            throw AddError("A menu command returns nothing to read and may change anything, so it is a write: pass --write. The app asks Approve or Deny before it runs.")
        }
        guard let candidate = report.candidates.first(where: { $0.id == request.candidateID }) ?? menuPath.map(MenuCommands.candidate) else {
            throw AddError("No candidate with id \(request.candidateID). Run `ergon scan` to list ids.")
        }
        try checkVisible(candidate, manifest)
        // A re-add that names nothing keeps the name the tool already has.
        let name = request.name ?? manifest.actions.first(where: { $0.id == candidate.id })?.name ?? defaultName(candidate)
        guard name.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) != nil else {
            throw AddError("Tool name \(name) must start with a letter and use only letters, digits, and _ (at most 64).")
        }
        if let clash = manifest.actions.first(where: { $0.name == name && $0.id != candidate.id }) {
            throw AddError("The name \(name) is already used by \(clash.id). Pass --name.")
        }
        // A write added with --read-context also owns the name of its read.
        if let clash = manifest.actions.first(where: { $0.readContext == true && $0.name + "Context" == name && $0.id != candidate.id }) {
            throw AddError("The name \(name) is already used by the read that --read-context generated for \(clash.name). Pass --name.")
        }
        let existing = manifest.actions.first { $0.id == candidate.id }
        let fallback = "Calls \(candidate.qualifiedName) in \(manifest.app)."
        // An earlier fallback is replaced; text the developer chose or accepted is kept.
        let kept = existing?.description == fallback ? nil : existing?.description
        let description = request.description ?? kept ?? defaultDescription(candidate, app: manifest.app)
        let proposed = request.description == nil && kept == nil && description == candidate.proposedDescription ? description : nil
        var limits = existing?.limits ?? [:]
        for item in request.limits {
            let (input, limit) = try parseLimit(item, inputs: candidate.binding.inputs)
            limits[input] = limit
        }
        if request.preview == true, effect != .write {
            throw AddError("--preview is for writes: it sets the text of the approval sheet.")
        }
        let live = try liveChoice(request, existing: existing, candidate: candidate, effect: effect)
        if request.showChanges == true, effect != .write {
            throw AddError("--show-changes is for writes: it shows in the approval sheet what the write would change.")
        }
        if request.showChanges == true, live.receiver == nil {
            throw AddError("--show-changes needs --receiver: the action is tried on the live object without letting it write.")
        }
        if request.readContext == true, effect != .write || live.context != .selection {
            throw AddError("--read-context is for writes with --context selection: it adds a read of what the write is pinned to.")
        }
        let readContext = effect == .write && live.context == .selection && (request.readContext ?? existing?.readContext) == true
        if readContext {
            let readName = name + "Context"
            if let clash = manifest.actions.first(where: { ($0.name == readName || ($0.readContext == true && $0.name + "Context" == readName)) && $0.id != candidate.id }) {
                throw AddError("--read-context would add a read named \(readName), and \(clash.name == readName ? clash.id : "the read of \(clash.name)") already has that name. Pass --name for this write, or --no-read-context.")
            }
            guard readName.count <= 64 else {
                throw AddError("--read-context would add a read named \(readName), which is longer than 64 characters. Pass a shorter --name.")
            }
        }
        let showChanges = effect == .write && live.receiver != nil && (request.showChanges ?? existing?.showChanges) == true
        if request.strong == true, effect != .write {
            throw AddError("--strong is for writes: it asks for Touch ID or the password before the write runs. Reads never ask.")
        }
        if let rule = request.repeats, rule != .window, effect != .write {
            throw AddError("--exactly-once and --repeatable are for writes: they say when the same call is a duplicate. Reads always run.")
        }
        let accepted = try EffectGate.accepted(
            candidate, effect: effect, existing: existing, acceptNow: request.acceptEffect, name: name)
        var repeats: ErgonManifest.Action.Repeats?
        var repeatsInferred: Bool?
        switch request.repeats {
        case .window?: repeats = nil
        case .exactlyOnce?: repeats = .exactlyOnce
        case .repeatable?: repeats = .repeatable
        case nil:
            repeats = existing?.repeats
            repeatsInferred = existing?.repeatsInferred
            // A write with no arguments is a command on the app as it is now ("move the window
            // left", "restore"). Nothing in the call tells a retry from a new request, so the 10
            // minute rule would refuse normal use. It still asks for approval every time.
            if existing == nil, effect == .write, candidate.binding.inputs.isEmpty {
                repeats = .repeatable
                repeatsInferred = true
            }
        }
        let action = ErgonManifest.Action(id: candidate.id, name: name, effect: effect, description: description,
                                          snapshot: candidateSnapshot(candidate), verify: request.example ?? existing?.verify,
                                          limits: limits.isEmpty ? nil : limits,
                                          check: (request.check ?? existing?.check) == true ? true : nil,
                                          preview: effect == .write && (request.preview ?? existing?.preview) == true ? true : nil,
                                          receiver: live.receiver, context: live.context,
                                          strong: effect == .write && (request.strong ?? existing?.strong) == true ? true : nil,
                                          repeats: effect == .write ? repeats : nil, showChanges: showChanges ? true : nil,
                                          readContext: readContext ? true : nil, acceptedEffects: accepted,
                                          prompt: Self.promptText(request.prompt) ?? existing?.prompt,
                                          repeatsInferred: effect == .write && repeats == .repeatable ? repeatsInferred : nil,
                                          needsApp: try needsApp(request, effect: effect, existing: existing, candidate: candidate, receiver: live.receiver))
        let generator = CodeGenerator(appName: manifest.app, targetModule: generatedModule(manifest), about: manifest.about, callLimits: manifest.callLimits)
        do { _ = try generator.code(for: candidate, action: action) }
        catch let error as NotGeneratable { throw AddError("Cannot add \(candidate.id): \(error.description)") }

        if let about = request.about { manifest.about = try Self.aboutText(about) }
        if let limits = request.callLimits { manifest.callLimits = try Self.callLimits(limits, existing: manifest.callLimits) }
        manifest.actions.removeAll { $0.id == candidate.id }
        manifest.actions.append(action)
        manifest.actions.sort { $0.name < $1.name }
        return (manifest, proposed)
    }

    /// One printable line, nil when empty.
    static func promptText(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }
        let trimmed = String(String.UnicodeScalarView(line)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(300))
    }

    public func remove(name: String) throws -> ErgonManifest {
        guard var manifest = try loadManifest() else { throw AddError("No ergon.json in \(root).") }
        guard manifest.actions.contains(where: { $0.name == name }) else {
            throw AddError("No action named \(name). Actions: \(manifest.actions.map(\.name).joined(separator: ", "))")
        }
        manifest.actions.removeAll { $0.name == name }
        return manifest
    }

    func defaultName(_ candidate: Candidate) -> String {
        if candidate.kind == .appIntent {
            var name = candidate.signature.name
            if name.hasSuffix("Intent"), name.count > 6 { name = String(name.dropLast(6)) }
            return name.prefix(1).lowercased() + name.dropFirst()
        }
        return candidate.signature.name
    }

    func defaultDescription(_ candidate: Candidate, app: String) -> String {
        // The same text scan judges: an intent's description, title and summary, or the doc
        // comment's first paragraph and what it says is returned.
        // Thin text is filled out with what the declaration shows.
        if MenuCommands.path(ofID: candidate.id) != nil {
            return "Ask the user to run the menu command \(candidate.qualifiedName) in \(app). It runs only if the user clicks Approve, and not while the menu item is disabled."
        }
        if let proposed = candidate.proposedDescription { return proposed }
        if let text = Descriptions.text(for: candidate).description { return text }
        return "Calls \(candidate.qualifiedName) in \(app)."
    }

    // MARK: Plan

    /// Every change needed to make the project match `manifest`. Pure: reads files, writes none.
    public func plan(_ manifest: ErgonManifest, force: Bool = false, replacingErgonPath: String? = nil) throws -> [FileChange] {
        var manifest = manifest
        var changes: [FileChange] = []
        func change(_ path: String, _ new: String?, note: String? = nil) {
            let old = read(path)
            if old != new { changes.append(FileChange(path: path, old: old, new: new, note: note)) }
        }
        let targetPath = manifest.target.path
        let actionsPath = targetPath + "/" + Self.actionsFile
        let entryPath = targetPath + "/" + Self.entryFile

        for path in [actionsPath, entryPath] {
            guard let text = read(path) else { continue }
            switch stampState(text) {
            case .foreign: throw AddError("\(path) exists and was not written by ergon. Move it away first.")
            case .edited where !force:
                throw AddError("\(path) was edited by hand since ergon wrote it. Move your changes out of it, or pass --force to overwrite them.")
            default: break
            }
        }

        let active = !manifest.actions.isEmpty
        // The running app serves every write, for the approval, and every tool that answers from
        // what the app holds in memory.
        let live = manifest.actions.contains { $0.effect == .write || $0.needsRunningApp }
        var actionsText: String?
        if active {
            let report = try scan(manifest)
            var pairs: [(ErgonManifest.Action, Candidate)] = []
            var problems: [String] = []
            for action in manifest.actions {
                guard let candidate = report.candidates.first(where: { $0.id == action.id }) else {
                    problems.append("\(action.name): \(action.id) is no longer in the sources. Run `ergon remove \(action.name)` or restore it.")
                    continue
                }
                if candidateSnapshot(candidate) != action.snapshot {
                    problems.append("\(action.name): \(action.id) changed since it was added. Review it, then run `ergon add '\(action.id)' --\(action.effect.rawValue)` to accept.")
                    continue
                }
                pairs.append((action, candidate))
            }
            if !problems.isEmpty { throw AddError(problems.joined(separator: "\n")) }
            actionsText = try CodeGenerator(appName: manifest.app, targetModule: generatedModule(manifest), about: manifest.about, callLimits: manifest.callLimits).actionsFile(pairs)
        }
        change(actionsPath, actionsText)

        if let entry = manifest.entry {
            switch entry.style {
            case .attribute:
                guard let appType = entry.appType, let text = read(entry.file) else {
                    throw AddError("\(entry.file), recorded in ergon.json as the app entry, is missing.")
                }
                let generator = CodeGenerator(appName: manifest.app, targetModule: generatedModule(manifest), about: manifest.about, callLimits: manifest.callLimits)
                change(entryPath, active ? generator.entryFile(appType: appType, live: live) : nil)
                let attribute = entry.attribute ?? "main"
                let edited = active ? removeMainAttribute(text, typeName: appType)
                    : restoreMainAttribute(text, typeName: appType, attribute: attribute)
                change(entry.file, edited, note: active
                    ? "@\(attribute) moves from \(appType) to the generated ErgonEntry\(attribute == "main" ? "" : " as @main"), which starts the MCP server for `\(manifest.app) mcp` and otherwise calls \(appType).main()."
                    : "@\(attribute) goes back to \(appType) because no actions are left.")
            case .mainSwift:
                guard let text = read(entry.file) else { throw AddError("\(entry.file) is missing.") }
                change(entry.file, editMainSwift(text, appName: active ? manifest.app : nil, live: live, about: manifest.about, limits: CodeGenerator.limitsArgument(manifest.callLimits)), note: active
                    ? (live ? "Three marked lines start the MCP server for `\(manifest.app) mcp` and, once the app has launched, serve its writes for approval."
                        : "Two marked lines start the MCP server for `\(manifest.app) mcp` before the app runs.")
                    : "The marked lines are removed because no actions are left.")
            }
        }

        if let edit = try xcodeProjectChange(manifest, active: active, actionsPath: actionsPath, entryPath: entryPath,
                                               replacedErgonPath: replacingErgonPath) {
            change(edit.path, edit.text, note: edit.note)
            manifest.target.addedFrameworksPhase = edit.ownsFrameworksPhase ? true : nil
        }

        if manifest.target.kind == .swiftpm, active, let name = manifest.target.name, let text = read("Package.swift") {
            let edit = try ergonDependencyEdit(text, targetName: name, dependency: manifest.ergon, root: root)
            change("Package.swift", edit.text, note: "Adds the ergon package and the ErgonMCP product to \(name).")
            // Recorded once, when ergon writes its lines; later plans find them and add nothing.
            if edit.text != text, manifest.target.addedCommas == nil { manifest.target.addedCommas = edit.commas }
        }
        for edit in try liveSiteEdits(manifest, skipping: [actionsPath, entryPath]) {
            change(edit.path, edit.text, note: edit.note)
        }
        change(ErgonManifest.fileName, try manifest.encoded())
        return changes
    }

    /// The model classes that `--receiver current` looks up in a window: a SwiftUI view holds
    /// the instance, so only the view can say which one its window shows.
    func liveModelTypes(_ manifest: ErgonManifest) throws -> Set<String> {
        let wanted = manifest.actions.filter { $0.receiver == .current }
        guard !wanted.isEmpty else { return [] }
        let models: Set<String> = ["Observable", "ObservableObject", "ReferenceFileDocument"]
        let candidates = try scan(manifest).candidates
        var types = Set<String>()
        for action in wanted {
            guard let receiver = candidates.first(where: { $0.id == action.id })?.binding.receiver,
                let base = receiver.liveBase, models.contains(base), let type = receiver.type
            else { continue }
            types.insert(type)
        }
        return types
    }

    /// One sentence for each model class that a tool looks up in a window while no view of the
    /// app says which window shows which one, after the edits of ``liveSiteEdits(_:skipping:)``.
    /// It names the view that holds the model, when the sources show one.
    public func unattachedLiveModels(_ manifest: ErgonManifest) throws -> [String] {
        let types = try liveModelTypes(manifest)
        guard !types.isEmpty else { return [] }
        let base = URL(fileURLWithPath: root + "/" + manifest.target.path).standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let prefix = URL(fileURLWithPath: root).standardizedFileURL.path + "/"
        var attached = Set<String>()
        var holders: [(holder: LiveHolder, file: String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix), !path.hasSuffix(".generated.swift") else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard let original = read(relative), types.contains(where: { original.contains($0) }) else { continue }
            let text = LiveSites.attach(types, in: original) ?? original
            attached.formUnion(LiveSites.find(in: text).filter { $0.kind == .ergonLive }.map(\.type))
            holders += LiveSites.holders(of: types, in: text).map { ($0, relative) }
        }
        return types.subtracting(attached).sorted().map { type in
            let example = type.prefix(1).lowercased() + type.dropFirst()
            let start = "No view says which \(type) its window shows, so a call finds none. "
            // A view's own state first: that is where a window gets its model.
            guard let found = holders.filter({ $0.holder.type == type }).sorted(by: { $0.holder.isViewState && !$1.holder.isViewState }).first else {
                return start + "Add `.ergonLive(\(example))` to the SwiftUI view that holds it (and `import ErgonMCP`)."
            }
            return start + "Add `.ergonLive(\(found.holder.property))` to the body of \(found.holder.view), which holds it at \(found.file):\(found.holder.line) (and `import ErgonMCP`)."
        }
    }

    /// Where a view of the app already publishes such a model as a focused value, it gets
    /// `.ergonLive(model)` on the same line, marked, so the developer writes nothing. The edits
    /// of an earlier plan that are no longer needed go away.
    func liveSiteEdits(_ manifest: ErgonManifest, skipping: [String]) throws -> [(path: String, text: String, note: String)] {
        let types = try liveModelTypes(manifest)
        let base = URL(fileURLWithPath: root + "/" + manifest.target.path).standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var edits: [(String, String, String)] = []
        let prefix = URL(fileURLWithPath: root).standardizedFileURL.path + "/"
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard !skipping.contains(relative), let text = read(relative),
                text.contains(LiveSites.marker) || (!types.isEmpty && text.contains("focused"))
            else { continue }
            guard let edited = LiveSites.attach(types, in: text) else { continue }
            let added = LiveSites.find(in: edited).filter { site in
                site.kind == .ergonLive && edited.contains(".ergonLive(\(site.expression)) /* \(LiveSites.marker) */")
            }
            let note = added.isEmpty
                ? "The marked `.ergonLive` is removed because no tool uses that model any more."
                : "`.ergonLive(\(added[0].expression))` goes where \(added[0].view) publishes its \(added[0].type) as a focused value. "
                    + "SwiftUI gives focused values to the active app only, so this is how Ergon finds each window's \(added[0].type) while the user is in another app."
            edits.append((relative, edited, note))
        }
        return edits.sorted { $0.0 < $1.0 }
    }

    // MARK: Apply

    /// Writes each change atomically (temp file and rename) after checking the path is one ergon
    /// may write: ergon.json, Package.swift, or a file inside the target folder. Never follows symlinks.
    public func apply(_ changes: [FileChange], manifest: ErgonManifest) throws {
        let targetRoot = root + "/" + manifest.target.path
        for change in changes {
            // Paths come from ergon.json and generated names. Reject anything that could climb out.
            guard !change.path.hasPrefix("/"), !change.path.split(separator: "/").contains("..") else {
                throw AddError("Refusing to write \(change.path): not a plain relative path.")
            }
            let full = root + "/" + change.path
            let allowed = full == root + "/" + ErgonManifest.fileName
                || (manifest.target.kind == .swiftpm && full == root + "/Package.swift")
                || (manifest.target.project.map { full == root + "/" + $0 + "/project.pbxproj" } ?? false)
                || full.hasPrefix(targetRoot + "/")
            guard allowed else { throw AddError("Refusing to write \(change.path): outside the target folder.") }
            let directory = (full as NSString).deletingLastPathComponent
            guard let resolved = realpath(directory, nil) else { throw AddError("Missing folder for \(change.path).") }
            let realDirectory = String(cString: resolved)
            free(resolved)
            guard realDirectory == root || realDirectory.hasPrefix(root + "/") else {
                throw AddError("Refusing to write \(change.path): its folder resolves outside the project.")
            }
            var info = stat()
            if lstat(full, &info) == 0, info.st_mode & S_IFMT != S_IFREG {
                throw AddError("Refusing to write \(change.path): not a regular file.")
            }
            guard let new = change.new else {
                // ergon.json is ergon's own file; `ergon remove --all` deletes it last.
                guard let old = change.old, change.path == ErgonManifest.fileName || stampState(old) != .foreign else {
                    throw AddError("Refusing to delete \(change.path): ergon deletes only files it generated.")
                }
                guard unlink(full) == 0 else { throw AddError("Could not delete \(change.path).") }
                continue
            }
            let temp = realDirectory + "/.\((full as NSString).lastPathComponent).ergon-\(getpid()).tmp"
            let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw AddError("Could not create a temporary file for \(change.path).") }
            let bytes = Array(new.utf8)
            let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            let synced = fsync(fd) == 0
            close(fd)
            guard written == bytes.count, synced, rename(temp, realDirectory + "/" + (full as NSString).lastPathComponent) == 0 else {
                unlink(temp)
                throw AddError("Could not write \(change.path).")
            }
        }
    }
}

extension Workspace {
    /// The hooks ergon.json asks for that no Swift file in the project names outside the
    /// generated files, as `warning:` text. Read from sources, so it works before a build;
    /// the built app's `mcp --check` gives the final answer.
    public func missingHookWarnings(_ manifest: ErgonManifest) -> [String] {
        let wanted = manifest.actions.flatMap { action -> [(String, String, Bool)] in
            let name = action.name.prefix(1).uppercased() + action.name.dropFirst()
            return (action.check == true ? [(action.name, "ErgonCheck\(name)", true)] : [])
                + (action.preview == true && action.effect == .write ? [(action.name, "ErgonPreview\(name)", false)] : [])
        }
        guard !wanted.isEmpty else { return [] }
        var sources = ""
        let skipped: Set<String> = [".build", ".git", "DerivedData", ".swiftpm"]
        let files = FileManager.default.enumerator(atPath: root)
        while let relative = files?.nextObject() as? String {
            let parts = relative.split(separator: "/").map(String.init)
            if parts.contains(where: skipped.contains) {
                if skipped.contains(parts.last ?? "") { files?.skipDescendants() }
                continue
            }
            guard relative.hasSuffix(".swift"), !relative.hasSuffix(".generated.swift"), let text = read(relative) else { continue }
            sources += text + "\n"
        }
        return wanted.compactMap { tool, hook, isCheck in
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: hook) + "\\b"
            guard sources.range(of: pattern, options: .regularExpression) == nil else { return nil }
            let effect = isCheck
                ? "Its check does not run, and `mcp --check` fails until it does."
                : "The approval prompt shows the plain preview."
            return "\(tool) asks for \(hook), but no Swift file in the project conforms ErgonActions to it. \(effect)"
        }
    }
}
