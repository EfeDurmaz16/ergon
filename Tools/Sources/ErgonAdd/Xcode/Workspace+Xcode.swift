import ErgonScan
import ErgonVerify
import Foundation

// `ergon add` for an Xcode app: the target comes from the .xcodeproj, and the project file gets the
// package, the ErgonMCP product and the generated files. See XcodeProjectEditor.

/// What `ergon add` asks for on an Xcode project before it can pick for the developer.
public enum XcodeChoice: Equatable, Sendable {
    /// Several app targets: pass `--target`.
    case target([String])
    /// Several shared schemes run the target, none named after it: pass `--scheme`.
    case scheme(target: String, [String])
}

/// The command that builds an Xcode app for `ergon call` and `ergon verify`, and what to know about it.
public struct XcodeBuildPlan: Equatable, Sendable {
    /// The line as a person reads or pastes it. Only shown: never given to a shell.
    public var command: String
    public var notes: [String]
    /// What runs: `xcodebuild` and its arguments, one element each, for an argument-list process.
    public var arguments: [String] = []
}

/// One argument of an Ergon build line: what xcodebuild receives, and how the shown line writes it.
struct XcodeArgument: Equatable {
    var raw: String
    var shown: String
    /// Shown as it is: a fixed word of Ergon's own.
    static func word(_ text: String) -> XcodeArgument { .init(raw: text, shown: text) }
    /// Always quoted in the shown line: a path or a name.
    static func quoted(_ text: String, prefix: String = "") -> XcodeArgument {
        .init(raw: prefix + text, shown: prefix + ShellWord.quoted(text))
    }
    /// Bare when every scalar is ASCII and safe, else quoted.
    static func checked(_ text: String, also: String) -> XcodeArgument { .init(raw: text, shown: ShellWord.shown(text, also: also)) }
}

extension Array where Element == XcodeArgument {
    var line: String { map(\.shown).joined(separator: " ") }
    var raw: [String] { map(\.raw) }
}

extension Workspace {
    // MARK: Xcode projects

    /// Where Ergon's Xcode builds of all projects live: outside every source tree, so a
    /// project's own SwiftLint or file scan never sees them, and apart from Xcode's DerivedData.
    /// ERGON_BUILD_CACHE moves it.
    public static var xcodeCacheRoot: String {
        if let custom = ProcessInfo.processInfo.environment["ERGON_BUILD_CACHE"], !custom.isEmpty { return custom }
        return NSHomeDirectory() + "/Library/Caches/Ergon/Build"
    }

    /// Where `xcodeBuild` puts this project's app, derived data and packages: one folder per
    /// project, named after its folder plus a hash of its path, reused by every `ergon build`.
    public var xcodeBuildFolder: String {
        let name = String((root as NSString).lastPathComponent.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return Self.xcodeCacheRoot + "/" + name + "-" + sha256(root).prefix(12)
    }

    /// Where builds before Ergon 0.3 went, inside the project. `ergon build` says to remove it.
    public static let legacyXcodeBuildFolder = ".build/xcode"

    /// The size in bytes of `xcodeBuildFolder`, or nil when there is no build yet.
    public func xcodeBuildCacheSize() -> Int64? {
        let folder = xcodeBuildFolder
        guard FileManager.default.fileExists(atPath: folder),
              let files = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
        else { return nil }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Removes this project's build cache, and nothing else: the folder must sit directly in
    /// `xcodeCacheRoot`. Returns whether there was one.
    @discardableResult public func removeXcodeBuildCache() throws -> Bool {
        let folder = xcodeBuildFolder
        guard (folder as NSString).deletingLastPathComponent == Self.xcodeCacheRoot, !Self.xcodeCacheRoot.isEmpty else {
            throw AddError("\(folder) is not inside \(Self.xcodeCacheRoot); not removing it.")
        }
        guard FileManager.default.fileExists(atPath: folder) else { return false }
        try FileManager.default.removeItem(atPath: folder)
        return true
    }

    /// The command that builds an Xcode app target where `xcodeBinary` finds it.
    public func xcodeBuildCommand(_ manifest: ErgonManifest) -> String? { xcodeBuild(manifest)?.command }

    /// The xcodebuild flags that turn off this Mac's trust check for package plugins and Swift
    /// macros, and the `ergon build` option that passes each. They come from the command line of
    /// the person building, never from ergon.json: a committed file must not trust code for them.
    public static let xcodeTrustFlags: [(flag: String, option: String, what: String)] = [
        ("-skipPackagePluginValidation", "--trust-plugins", "package plugins"),
        ("-skipMacroValidation", "--trust-macros", "Swift macros"),
    ]

    /// Why ergon.json cannot be built as it is: it lists a trust flag in xcodebuildArguments.
    public static func xcodeTrustRefusal(_ manifest: ErgonManifest) -> String? {
        let listed = xcodeTrustFlags.filter { (manifest.target.xcodebuildArguments ?? []).contains($0.flag) }
        guard !listed.isEmpty else { return nil }
        return "ergon.json lists \(listed.map(\.flag).joined(separator: " and ")) in \"xcodebuildArguments\". That turns off the check that asks this Mac's user to trust \(listed.map(\.what).joined(separator: " and ")) before they run, for everyone who builds the project, so ergon does not take it from a file. Take it out of ergon.json, then pass \(listed.map(\.option).joined(separator: " ")) to ergon build (or ergon init) when you trust that code: it applies to that build only."
    }

    /// How to build an Xcode app target where `xcodeBinary` finds it: with its shared scheme
    /// (inside the workspace that holds the project, when there is one), else with `-target`.
    /// A target that signs with a team, or embeds signed frameworks such as Sparkle, does not
    /// launch from an ad hoc build, so the command builds it unsigned under a test bundle id.
    ///
    /// `trust` holds trust flags the person building passed (see `xcodeTrustFlags`); the same flags
    /// in ergon.json are left off the line, with a note.
    public func xcodeBuild(_ manifest: ErgonManifest, trust: [String] = []) -> XcodeBuildPlan? {
        guard let project = manifest.target.project, let name = manifest.target.name else { return nil }
        let quote = ReportRenderer.shellQuoted
        var (parts, notes) = xcodeOptions(manifest, project: project, target: name, trust: trust)
        if let signing = xcodeSigning(project: project, target: name) {
            parts += xcodeTestBundleIDs(signing, target: name)
            parts.append(.word("CODE_SIGNING_ALLOWED=NO"))
            let bundle = signing.bundleID.flatMap { $0.contains("$") ? nil : $0 + ".ergon-test" } ?? "its bundle id plus .ergon-test"
            notes.append("\(name) \(signing.reason). The command builds it unsigned as \(bundle), apart from your installed app.")
            if let dropped = xcodeDroppedEntitlements(project: project, target: name) { notes.append(dropped) }
        }
        if FileManager.default.fileExists(atPath: root + "/" + Self.legacyXcodeBuildFolder) {
            notes.append("An older Ergon build is in \(Self.legacyXcodeBuildFolder), inside the project, where SwiftLint and other tools see it. Builds now go to \(xcodeBuildFolder); remove the old one with: rm -rf \(quote(root + "/" + Self.legacyXcodeBuildFolder))")
        }
        if let problem = xcodeEntitlementsProblem(project: project, target: name) { notes.append(problem) }
        if let setup = xcodeGenerator(project: project, target: name, dependency: manifest.ergon), setup.inGit, !setup.specHasErgon {
            notes.append("\(setup.spec) also describes \(name). If you regenerate the project with \(setup.tool.rawValue), Ergon's changes go; add Ergon to the spec too: " + setup.specEdits.replacingOccurrences(of: "\n", with: " / "))
        }
        parts += [.word("COMPILER_INDEX_STORE_ENABLE=NO"), .quoted(xcodeBuildFolder, prefix: "SYMROOT="), .word("build")]
        return XcodeBuildPlan(command: parts.line, notes: notes, arguments: parts.raw)
    }

    /// `xcodebuild` and what it builds (workspace or project, scheme or target), before any build
    /// setting. Packages resolve inside the project, where the signing check finds binary frameworks.
    private func xcodeOptions(_ manifest: ErgonManifest, project: String, target name: String, trust: [String]) -> (parts: [XcodeArgument], notes: [String]) {
        let output = xcodeBuildFolder
        var notes: [String] = []
        var parts: [XcodeArgument] = [.word("xcodebuild")]
        let workspace = xcodeWorkspace(project: project)
        // A target for macOS and iOS builds for whichever the line names: name macOS.
        let multiplatform = (try? xcodeTargets(project))?.first { $0.name == name }?.multiplatform == true
        let name_ = Self.xcodeConfiguration(manifest)
        // Debug and Release are written bare, as before; a name with spaces is quoted.
        let configuration = XcodeArgument.checked(name_, also: "_-")
        if let scheme = manifest.target.scheme ?? xcodeScheme(project: project, target: name) {
            if let workspace {
                parts += [.word("-workspace"), .quoted(root + "/" + workspace)]
            } else {
                parts += [.word("-project"), .quoted(root + "/" + project)]
            }
            parts += [.word("-scheme"), .quoted(scheme), .word("-configuration"), configuration, .word("-derivedDataPath"), .quoted(output + "/DerivedData")]
            if multiplatform { parts += [.word("-destination"), .quoted("generic/platform=macOS")] }
        } else {
            // -derivedDataPath needs a scheme; this default keeps the logs and index out of
            // ~/Library/Developer/Xcode/DerivedData, and OBJROOT keeps intermediates out of build/.
            parts += [.word("-project"), .quoted(root + "/" + project), .word("-target"), .quoted(name), .word("-configuration"), configuration,
                      .quoted(output + "/DerivedData", prefix: "-IDECustomDerivedDataLocation="), .quoted(output + "/Intermediates", prefix: "OBJROOT=")]
            if multiplatform { parts += [.word("-sdk"), .word("macosx")] }
            if let workspace {
                notes.append("\(workspace) builds with a shared scheme, and no shared scheme builds \(name). In Xcode: Product > Scheme > Manage Schemes, tick Shared for it, then run ergon add again for the -workspace command.")
            }
        }
        parts += [.word("-clonedSourcePackagesDirPath"), .quoted(output + "/" + Self.sourcePackagesFolder)]
        let flags = Set(Self.xcodeTrustFlags.map(\.flag))
        let extra = (manifest.target.xcodebuildArguments ?? []).filter { !flags.contains($0) }
        parts += extra.map { .checked($0, also: "-_=./:") }
        let trusted = Self.xcodeTrustFlags.map(\.flag).filter(trust.contains)
        parts += trusted.map { .word($0) }
        if let refusal = Self.xcodeTrustRefusal(manifest) { notes.append(refusal) }
        notes += xcodeValidationNotes(project: project, target: name, arguments: trusted)
        return (parts, notes)
    }

    /// The executable `xcodeBuild` produces. nil when the names in ergon.json would lead out of
    /// the build folder, or when what is there is a link to somewhere outside it: doctor, verify,
    /// call and init run this path.
    public func xcodeBinary(_ manifest: ErgonManifest) -> String? {
        guard manifest.target.project != nil, let product = manifest.target.product else { return nil }
        let configuration = Self.xcodeConfiguration(manifest)
        guard ErgonManifest.isPlainName(product), ErgonManifest.isPlainName(configuration) else { return nil }
        let path = xcodeBuildFolder + "/\(configuration)/\(product).app/Contents/MacOS/\(product)"
        guard FileManager.default.fileExists(atPath: path) else { return path }
        guard let real = realpath(path, nil), let folder = realpath(xcodeBuildFolder, nil) else { return nil }
        defer { free(real); free(folder) }
        return String(cString: real).hasPrefix(String(cString: folder) + "/") ? path : nil
    }

    /// The build configuration `xcodeBuild` builds: the one `--configuration` picked, else Debug.
    static func xcodeConfiguration(_ manifest: ErgonManifest) -> String { manifest.target.configuration ?? "Debug" }

    /// The scheme and configuration `--scheme` and `--configuration` ask for, checked against the
    /// project. Several shared schemes that run the target, none named after it, need `--scheme`.
    func xcodeSchemeAndConfiguration(project: String, target: String, scheme: String?, configuration: String?) throws
        -> (scheme: String?, configuration: String?)
    {
        let schemes = xcodeSchemes(project: project, target: target)
        if let scheme {
            guard schemes.contains(scheme) else {
                throw AddError(schemes.isEmpty
                    ? "No shared scheme builds \(target), so there is no scheme to pick. Leave out --scheme, or share one in Xcode: Product > Scheme > Manage Schemes, tick Shared."
                    : "No shared scheme named \(scheme) runs \(target). Shared schemes that do: \(schemes.joined(separator: ", ")).")
            }
        } else if !schemes.contains(target), schemes.count > 1 {
            throw AddError(Self.schemeChoice(target: target, schemes: schemes))
        }
        if let configuration {
            let names = (read(project + "/project.pbxproj")).flatMap { try? XcodeProjectEditor.configurations($0) } ?? []
            guard names.contains(configuration) else {
                throw AddError("\(project) has no build configuration named \(configuration). It has: \(names.joined(separator: ", ")).")
            }
        }
        return (scheme, configuration)
    }

    /// The error for a target that several shared schemes run, none named after it.
    public static func schemeChoice(target: String, schemes: [String]) -> String {
        "Pass --scheme <name>. Shared schemes that run \(target): \(schemes.joined(separator: ", "))."
    }

    /// What the developer has to pick before the first `ergon add` on this Xcode project, given what
    /// they passed: an app target, then a scheme. nil when nothing is left to pick.
    public func xcodeChoiceNeeded(target: String?, scheme: String?) throws -> XcodeChoice? {
        guard try loadManifest() == nil, let project = try xcodeProject() else { return nil }
        let targets = try xcodeTargets(project)
        let name: String
        if let target {
            name = target
        } else {
            let main = targets.filter { !$0.isHelper }
            if main.count > 1 { return .target(main.map(\.name)) }
            guard let only = main.first else { return nil }
            name = only.name
        }
        guard scheme == nil else { return nil }
        let schemes = xcodeSchemes(project: project, target: name)
        return !schemes.contains(name) && schemes.count > 1 ? .scheme(target: name, schemes) : nil
    }

    /// The `.xcodeproj` to edit, relative to the root: the one `--project` names, the one at the
    /// root, or else the one a single folder below the root holds.
    func xcodeProject() throws -> String? {
        guard let project = try discoverXcodeProject() else { return nil }
        guard read(project + "/project.pbxproj") != nil else {
            throw AddError("\(project) has no project.pbxproj. ergon edits the pbxproj format only.")
        }
        return project
    }

    private func discoverXcodeProject() throws -> String? {
        let manager = FileManager.default
        func projects(in folder: String) -> [String] {
            ((try? manager.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".xcodeproj") }.sorted()
        }
        let project: String
        if let projectHint {
            project = projectHint
        } else {
            let atRoot = projects(in: root)
            guard atRoot.count <= 1 else {
                throw AddError("Found \(atRoot.joined(separator: ", ")). Pass --project <path to the .xcodeproj> to pick one.")
            }
            if let found = atRoot.first {
                project = found
            } else {
                var below: [String] = []
                for folder in ((try? manager.contentsOfDirectory(atPath: root)) ?? []).sorted()
                where !folder.hasPrefix(".") && !folder.hasSuffix(".xcodeproj") && !folder.hasSuffix(".xcworkspace") {
                    var isFolder: ObjCBool = false
                    guard manager.fileExists(atPath: root + "/" + folder, isDirectory: &isFolder), isFolder.boolValue else { continue }
                    below += projects(in: root + "/" + folder).map { folder + "/" + $0 }
                }
                guard below.count <= 1 else {
                    throw AddError("Found \(below.joined(separator: ", ")). Pass --project <path to the .xcodeproj> to pick one.")
                }
                guard let found = below.first else { return nil }
                project = found
            }
        }
        return project
    }

    /// The folder that holds `project`, absolute. Paths in the project are relative to it.
    func xcodeProjectFolder(_ project: String) -> String {
        ((root + "/" + project) as NSString).deletingLastPathComponent
    }

    /// App targets, with their files relative to the root.
    func xcodeTargets(_ project: String) throws -> [XcodeAppTarget] {
        let folder = xcodeProjectFolder(project)
        let toRoot = { (path: String) in relative(folder + "/" + path, to: root) }
        return try XcodeProjectEditor.appTargets(read(project + "/project.pbxproj") ?? "", projectFolder: folder).map {
            var target = $0
            target.sourceFiles = target.sourceFiles.map(toRoot)
            target.synchronizedFolders = target.synchronizedFolders.map(toRoot)
            return target
        }
    }

    /// A shared scheme that builds and runs `target` of `project`: the one named after the target
    /// first. Schemes live in the project, or in a workspace that holds it.
    func xcodeScheme(project: String, target: String) -> String? {
        let matches = xcodeSchemes(project: project, target: target)
        return matches.first { $0 == target } ?? matches.first
    }

    /// The shared schemes that build and run `target` of `project`, sorted by file name.
    func xcodeSchemes(project: String, target: String) -> [String] {
        var folders = [project + "/xcshareddata/xcschemes"]
        if let workspace = xcodeWorkspace(project: project) { folders.append(workspace + "/xcshareddata/xcschemes") }
        let container = (project as NSString).lastPathComponent
        var matches: [String] = []
        for folder in folders {
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: root + "/" + folder)) ?? []).sorted()
            for file in files where file.hasSuffix(".xcscheme") {
                guard let text = read(folder + "/" + file),
                      XcodeSchemes.runs(text, target: target, container: container) else { continue }
                matches.append((file as NSString).deletingPathExtension)
            }
        }
        return matches
    }

    /// The `.xcworkspace` next to the project or at the root that lists the project, such as the
    /// one CocoaPods writes. The project's own `project.xcworkspace` does not count.
    func xcodeWorkspace(project: String) -> String? {
        let projectPath = ((root + "/" + project) as NSString).standardizingPath
        var candidates = [""]
        let folder = (project as NSString).deletingLastPathComponent
        if !folder.isEmpty { candidates.append(folder + "/") }
        for prefix in candidates {
            let items = ((try? FileManager.default.contentsOfDirectory(atPath: root + "/" + prefix)) ?? []).sorted()
            for item in items where item.hasSuffix(".xcworkspace") {
                let workspace = prefix + item
                guard let text = read(workspace + "/contents.xcworkspacedata") else { continue }
                let base = ((root + "/" + workspace) as NSString).deletingLastPathComponent
                if XcodeSchemes.workspaceProjects(text, base: base).contains(projectPath) { return workspace }
            }
        }
        return nil
    }

    /// Why the app target does not build and run with the default signing, and its bundle id,
    /// or nil when it does.
    func xcodeSigning(project: String, target: String) -> (reason: String, bundleID: String?, others: [String: String])? {
        guard let text = read(project + "/project.pbxproj"),
              let info = try? XcodeProjectEditor.signing(text, target: target) else { return nil }
        var reasons: [String] = []
        if let team = info.team { reasons.append("signs with team \(team) (DEVELOPMENT_TEAM), which needs that team's certificate") }
        if let identity = info.identity, !Self.localIdentities.contains(identity), !identity.contains("$") {
            reasons.append("signs as \"\(identity)\" (CODE_SIGN_IDENTITY), which needs that certificate in your keychain")
        }
        if let profile = info.profile, !profile.contains("$") {
            reasons.append("uses the provisioning profile \(profile), which is installed only on its author's Macs")
        }
        let restricted = xcodeEntitlements(info, project: project).filter(Self.needsProfile)
        if info.team == nil, !restricted.isEmpty {
            reasons.append("has entitlements that need a team's provisioning profile (\(restricted.joined(separator: ", ")))")
        }
        if let framework = info.embeddedFrameworks.first {
            reasons.append("embeds \(framework), signed by its vendor, which an ad hoc signed app cannot load")
        }
        for identity in info.remotePackages {
            guard let framework = binaryFramework(identity) else { continue }
            reasons.append("links \(framework) from the \(identity) package, a binary framework signed by its vendor, which an ad hoc signed app cannot load")
            break
        }
        if let sandbox = xcodeSandbox(info, project: project) {
            reasons.append("runs in the App Sandbox (\(sandbox)), so a signed build keeps its receipts in its container, where `ergon call` and `ergon log` do not look")
        }
        guard !reasons.isEmpty else { return nil }
        return (reasons.joined(separator: ", and "), info.bundleID, info.otherBundleIDs)
    }

    /// Identities that sign without a certificate from Apple.
    static let localIdentities: Set<String> = ["", "-", "Sign to Run Locally"]

    /// Whether macOS lets only a binary signed with a team's provisioning profile carry `key`:
    /// iCloud, push, associated domains, keychain sharing and the other `com.apple.developer` ones.
    static func needsProfile(_ key: String) -> Bool {
        key.hasPrefix("com.apple.developer.") || key == "keychain-access-groups" || key == "com.apple.application-identifier"
    }

    /// The keys of the target's entitlements file, sorted. Empty when it has none or it is missing.
    func xcodeEntitlements(_ info: XcodeProjectEditor.Signing, project: String) -> [String] {
        guard let file = info.entitlements, !file.contains("$") else { return [] }
        let folder = (project as NSString).deletingLastPathComponent
        guard let text = read(folder.isEmpty ? file : folder + "/" + file),
              let plist = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any] else { return [] }
        return plist.keys.sorted()
    }

    /// An entitlements file that is missing (xcodebuild stops) or does not parse (Xcode then signs
    /// with none of its keys, without a word, so a locally signed build lacks them all).
    func xcodeEntitlementsProblem(project: String, target: String) -> String? {
        guard let text = read(project + "/project.pbxproj"),
              let info = try? XcodeProjectEditor.signing(text, target: target),
              let file = info.entitlements, !file.contains("$") else { return nil }
        let folder = (project as NSString).deletingLastPathComponent
        let path = folder.isEmpty ? file : folder + "/" + file
        guard let data = FileManager.default.contents(atPath: root + "/" + path) else {
            return "CODE_SIGN_ENTITLEMENTS names \(file), which is not in the project folder, so xcodebuild stops."
        }
        guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
            return "\((file as NSString).lastPathComponent) is not a valid property list (plutil -lint \(path) shows where). Xcode signs the app with none of its entitlements and does not say so."
        }
        return nil
    }

    /// What an unsigned test build of the target leaves out of its entitlements file, and why.
    func xcodeDroppedEntitlements(project: String, target: String) -> String? {
        guard let text = read(project + "/project.pbxproj"),
              let info = try? XcodeProjectEditor.signing(text, target: target), let file = info.entitlements else { return nil }
        let keys = xcodeEntitlements(info, project: project)
        guard !keys.isEmpty else { return nil }
        let restricted = keys.filter(Self.needsProfile)
        let sandbox = keys.filter { $0 == "com.apple.security.app-sandbox" }
        let runtime = keys.filter { $0.hasPrefix("com.apple.security.cs.") }
        let rest = keys.filter { !restricted.contains($0) && !sandbox.contains($0) && !runtime.contains($0) }
        var parts: [String] = []
        func list(_ keys: [String]) -> String { keys.joined(separator: ", ") + (keys.count == 1 ? " is" : " are") }
        if !restricted.isEmpty { parts.append("\(restricted.joined(separator: ", ")) need\(restricted.count == 1 ? "s" : "") your team's provisioning profile, so the app cannot use them in this build") }
        if !sandbox.isEmpty { parts.append("the App Sandbox is off, so receipts go where `ergon call` and `ergon log` look") }
        if !runtime.isEmpty { parts.append("\(list(runtime))\(runtime.count == 1 ? " a" : "") hardened runtime exception\(runtime.count == 1 ? "" : "s"), and the build has no hardened runtime") }
        if !rest.isEmpty { parts.append("\(rest.joined(separator: ", ")) only open\(rest.count == 1 ? "s" : "") the sandbox, which is off") }
        return "Unsigned, the build has none of the entitlements in \((file as NSString).lastPathComponent): " + parts.joined(separator: "; ") + ". The project's signing settings stay as they are; only the command line differs."
    }

    /// Inside `xcodeBuildFolder`: where the build line resolves Swift packages.
    public static let sourcePackagesFolder = "SourcePackages"

    /// A binary framework the resolved package `identity` ships, such as Sparkle.xcframework.
    /// SwiftPM unpacks those to SourcePackages/artifacts/<identity>/<target>/<name>.xcframework.
    private func binaryFramework(_ identity: String) -> String? {
        let artifacts = xcodeBuildFolder + "/" + Self.sourcePackagesFolder + "/artifacts/" + identity
        let manager = FileManager.default
        for target in ((try? manager.contentsOfDirectory(atPath: artifacts)) ?? []).sorted() {
            let items = ((try? manager.contentsOfDirectory(atPath: artifacts + "/" + target)) ?? []).sorted()
            if let framework = items.first(where: { $0.hasSuffix(".xcframework") }) { return framework }
        }
        return nil
    }

    /// Command-line xcodebuild refuses package plugins and macros that nobody approved in Xcode
    /// ("Validate plug-in", "Validate macro"). CodeEdit runs the SwiftLint plugin. A note names
    /// what was found and the flag that skips the check, which ergon never adds by itself: it is
    /// the developer's call that they trust the code.
    func xcodeValidationNotes(project: String, target: String, arguments: [String]) -> [String] {
        var notes: [String] = []
        let text = read(project + "/project.pbxproj") ?? ""
        let plugins = Set(text.components(separatedBy: "productName = \"plugin:").dropFirst().compactMap { $0.split(separator: "\"").first.map(String.init) }).sorted()
        if !plugins.isEmpty, !arguments.contains("-skipPackagePluginValidation") {
            notes.append("The project runs the package plugin\(plugins.count == 1 ? "" : "s") \(plugins.joined(separator: ", ")). Command-line xcodebuild stops at \"Validate plug-in\" until a plugin is trusted in Xcode. If you trust \(plugins.count == 1 ? "it" : "them"), trust \(plugins.count == 1 ? "it" : "them") in Xcode once, or pass --trust-plugins to ergon build, which adds -skipPackagePluginValidation to that build only.")
        }
        let macros = xcodeMacroPackages()
        if !macros.isEmpty, !arguments.contains("-skipMacroValidation") {
            notes.append("The package\(macros.count == 1 ? "" : "s") \(macros.joined(separator: ", ")) declare\(macros.count == 1 ? "s" : "") Swift macros. Command-line xcodebuild stops at \"Validate macro\" until a macro is trusted in Xcode. If you trust \(macros.count == 1 ? "it" : "them"), trust \(macros.count == 1 ? "it" : "them") in Xcode once, or pass --trust-macros to ergon build, which adds -skipMacroValidation to that build only.")
        }
        return notes
    }

    /// Resolved packages whose manifest declares a `.macro` target, by checkout folder name.
    func xcodeMacroPackages() -> [String] {
        let checkouts = xcodeBuildFolder + "/" + Self.sourcePackagesFolder + "/checkouts"
        return ((try? FileManager.default.contentsOfDirectory(atPath: checkouts)) ?? []).sorted().filter { name in
            guard let manifest = try? String(contentsOfFile: checkouts + "/" + name + "/Package.swift", encoding: .utf8) else { return false }
            return manifest.contains(".macro(")
        }
    }

    /// The command that resolves the app target's remote packages into `xcodeBuildFolder`, when it
    /// links some and they are not resolved yet. `ergon build` runs it first, so the signing check
    /// can see binary frameworks before the first build.
    public func xcodeResolveCommand(_ manifest: ErgonManifest) -> String? { xcodeResolve(manifest)?.command }

    /// `xcodeResolveCommand`, with the argument list that runs it.
    public func xcodeResolve(_ manifest: ErgonManifest, trust: [String] = []) -> (command: String, arguments: [String])? {
        guard let project = manifest.target.project, let name = manifest.target.name,
              let text = read(project + "/project.pbxproj"),
              let info = try? XcodeProjectEditor.signing(text, target: name), !info.remotePackages.isEmpty else { return nil }
        let checkouts = xcodeBuildFolder + "/" + Self.sourcePackagesFolder + "/checkouts"
        guard !FileManager.default.fileExists(atPath: checkouts) else { return nil }
        let parts = xcodeOptions(manifest, project: project, target: name, trust: trust).parts + [.word("-resolvePackageDependencies")]
        return (parts.line, parts.raw)
    }

    /// Build settings that give the app target a test bundle id. Each target reads
    /// ERGON_BUNDLE_ID_<its name>, and keeps its own id when that is not set (Pods, packages).
    /// Targets whose id starts with the app's (extensions, login items) move under the test id
    /// too, because Xcode refuses to embed a bundle whose id does not start with the app's.
    func xcodeTestBundleIDs(_ signing: (reason: String, bundleID: String?, others: [String: String]), target name: String) -> [XcodeArgument] {
        guard let app = signing.bundleID else { return [] }
        var parts: [XcodeArgument] = [.quoted("PRODUCT_BUNDLE_IDENTIFIER=$(ERGON_BUNDLE_ID_$(TARGET_NAME:c99extidentifier):default=$(inherited))"),
                                      .quoted("ERGON_BUNDLE_ID_\(c99Identifier(name))=\(app).ergon-test")]
        for (other, id) in signing.others.sorted(by: { $0.key < $1.key }) where id.hasPrefix(app + ".") {
            parts.append(.quoted("ERGON_BUNDLE_ID_\(c99Identifier(other))=\(app).ergon-test\(id.dropFirst(app.count))"))
        }
        return parts
    }

    /// Xcode's `c99extidentifier`: letters, digits and underscores, not starting with a digit.
    func c99Identifier(_ name: String) -> String {
        var text = String(name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
        if let first = text.first, first.isNumber { text = "_" + text }
        return text
    }

    /// What a sandboxed app target needs once it is signed and shipped, or nothing when the target
    /// is not sandboxed. Checked on a signed, sandboxed, hardened build: the live socket and the
    /// receipt log land in the container, the app's own `mcp` reaches them with no extra
    /// entitlement, and `mcp --register` may not write the shared catalog. See docs/shipping.md.
    public func xcodeSandboxNotes(_ manifest: ErgonManifest) -> [String] {
        guard let project = manifest.target.project, let name = manifest.target.name,
              let text = read(project + "/project.pbxproj"),
              let info = try? XcodeProjectEditor.signing(text, target: name),
              let sandbox = xcodeSandbox(info, project: project) else { return [] }
        let product = manifest.target.product ?? name
        let id = info.bundleID.flatMap { $0.contains("$") ? nil : $0 } ?? "<bundle id>"
        let container = "~/Library/Containers/\(id)/Data"
        let safe = manifest.app.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return [
            "\(name) runs in the App Sandbox (\(sandbox)). Signed, it keeps its receipts and live socket in its container, \(container). Ergon needs no extra entitlement: its own `mcp` runs in the same sandbox and reaches the socket there.",
            "Read its receipts with: ergon log --dir \"$HOME/Library/Containers/\(id)/Data/Library/Application Support/\(safe.isEmpty ? "App" : safe)/Ergon\"",
            "It cannot register itself in the shared catalog. Run `ergon catalog register <path to \(product).app>/Contents/MacOS/\(product)` after each install.",
        ]
    }

    /// What an app that deploys below macOS 14 should know: the access pane needs macOS 14, and
    /// macOS 13 support was built and verified on a newer macOS only. Empty at macOS 14 or later,
    /// or when the deployment target cannot be read.
    public func deploymentNotes(_ manifest: ErgonManifest) -> [String] {
        let deployment: String?
        if let project = manifest.target.project, let name = manifest.target.name {
            guard let targets = try? xcodeTargets(project) else { return [] }
            deployment = targets.first { $0.name == name }?.deploymentTarget
        } else {
            guard let package = read("Package.swift"),
                  let match = package.range(of: #"\.macOS\(\s*(?:\.v([0-9_]+)|"([0-9.]+)")\s*\)"#, options: .regularExpression)
            else { return [] }
            deployment = String(package[match]).replacingOccurrences(of: #"[^0-9._]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "_", with: ".").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        guard let deployment, versionLess(deployment, "14.0") else { return [] }
        return [
            "The app deploys to macOS \(deployment). ErgonMCP runs there, but the access pane (ErgonAccess) needs macOS 14: show it inside `if #available(macOS 14, *)`.",
            "macOS 13 support was built and verified on macOS 27.2 only. It has not been run on a real macOS 13 machine.",
        ]
    }

    /// Where the App Sandbox is turned on for the target, or nil when it is off.
    private func xcodeSandbox(_ info: XcodeProjectEditor.Signing, project: String) -> String? {
        if info.sandboxSetting == "YES" { return "ENABLE_APP_SANDBOX" }
        guard let file = info.entitlements, !file.contains("$") else { return nil }
        let folder = (project as NSString).deletingLastPathComponent
        let path = folder.isEmpty ? file : folder + "/" + file
        guard let text = read(path), let key = text.range(of: "<key>com.apple.security.app-sandbox</key>") else { return nil }
        let rest = text[key.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.hasPrefix("<true/>") ? (file as NSString).lastPathComponent : nil
    }

    /// Swift files of the project's framework and library targets, by path relative to the root,
    /// with the module each compiles in.
    func xcodeLibraryModules(_ project: String) -> [String: String] {
        let folder = xcodeProjectFolder(project)
        guard let text = read(project + "/project.pbxproj"),
              let modules = try? XcodeProjectEditor.libraryModules(text, projectFolder: folder) else { return [:] }
        return Dictionary(modules.map { key, module in
            let path = relative(folder + "/" + key, to: root)
            return (key.hasSuffix("/") && !path.hasSuffix("/") ? path + "/" : path, module)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The `.xcodeproj` `ergon add` would edit here, or nil (none, or several), for `ergon doctor`.
    public func findXcodeProject() -> String? { (try? discoverXcodeProject()) ?? nil }

    /// What `ergon doctor` checks in an Xcode app's project.
    public enum XcodeLink: Equatable, Sendable {
        case linked
        /// The app target links no ErgonMCP: removed by hand, or the project was reset.
        case notLinked
        case missingProject(String)
        case missingTarget(String)
    }

    public func xcodeLink(_ manifest: ErgonManifest) -> XcodeLink? {
        guard manifest.target.kind == .xcode, let project = manifest.target.project, let name = manifest.target.name else { return nil }
        guard let text = read(project + "/project.pbxproj") else { return .missingProject(project) }
        switch try? XcodeProjectEditor.linksErgon(text, target: name) {
        case true?: return .linked
        case false?: return .notLinked
        default: return .missingTarget(name)
        }
    }

    /// One build setting of `target` as `xcodebuild -showBuildSettings` resolves it, or nil when
    /// xcodebuild is missing, fails or takes over a minute. ERGON_XCODEBUILD_SETTINGS=0 skips it.
    func xcodebuildSetting(_ key: String, project: String, target: String) -> String? {
        guard ProcessInfo.processInfo.environment["ERGON_XCODEBUILD_SETTINGS"] != "0",
              FileManager.default.isExecutableFile(atPath: "/usr/bin/xcodebuild") else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        // Even -showBuildSettings writes a folder in Xcode's DerivedData unless told otherwise.
        process.arguments = ["-showBuildSettings", "-json", "-project", root + "/" + project, "-target", target,
                             "-IDECustomDerivedDataLocation=" + xcodeBuildFolder + "/DerivedData"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationStatus == 0,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let settings = list.first?["buildSettings"] as? [String: Any],
              let value = settings[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    /// Adds the Swift file at `path` (relative to the workspace root) to `target`'s Sources
    /// phase in `project` (the .xcodeproj, relative to the root), and writes the project.
    /// Returns false when nothing changed: the file is already in the phase, or a synchronized
    /// folder of the target already covers it. Every object it does not touch keeps its bytes,
    /// and `xcodeRemoveSource` gives back the project as it was.
    @discardableResult
    public func xcodeAddSource(_ path: String, target: String, project: String) throws -> Bool {
        try xcodeEditSource(path, target: target, project: project, add: true)
    }

    /// Takes the Swift file at `path` out of the project again: its build files, its reference
    /// and its place in its group. Returns false when the project has no reference to it.
    @discardableResult
    public func xcodeRemoveSource(_ path: String, target: String, project: String) throws -> Bool {
        try xcodeEditSource(path, target: target, project: project, add: false)
    }

    private func xcodeEditSource(_ path: String, target: String, project: String, add: Bool) throws -> Bool {
        let file = project + "/project.pbxproj"
        guard let text = read(file) else { throw AddError("No \(file) in \(root).") }
        let folder = xcodeProjectFolder(project)
        let relativePath = relative(root + "/" + path, to: folder)
        guard let edited = try XcodeProjectEditor.editSource(relativePath, in: text, targetName: target, add: add, projectFolder: folder,
                                                                 projectName: ((project as NSString).lastPathComponent as NSString).deletingPathExtension),
              edited != text else { return false }
        try Data(edited.utf8).write(to: URL(fileURLWithPath: root + "/" + file), options: .atomic)
        return true
    }

    /// A target's platforms in words, for messages: "iphoneos", or "iphoneos, Mac Catalyst".
    static func platformWords(_ target: XcodeAppTarget) -> String {
        let platforms = target.supportedPlatforms.isEmpty ? [target.sdk ?? "another platform"] : target.supportedPlatforms.filter { !$0.hasSuffix("simulator") }
        return (platforms + (target.catalyst ? ["Mac Catalyst"] : [])).joined(separator: ", ")
    }

    /// The lowest macOS ErgonMCP supports. Keep in step with the package's platforms.
    static let minimumMacOS = "13.0"

    func newXcodeManifest(_ request: AddRequest, project: String, dependency: ErgonManifest.Dependency) throws -> ErgonManifest {
        let targets = try xcodeTargets(project)
        var chosen: XcodeAppTarget
        if let name = request.target {
            guard let match = targets.first(where: { $0.name == name }) else {
                throw AddError("\(project) has no app target named \(name). App targets: \(targets.map(\.name).joined(separator: ", "))")
            }
            chosen = match
        } else {
            // A login item or helper app that another app target embeds is never the one meant,
            // nor is an app that does not build for macOS (an iOS app, an iPad app on Catalyst).
            let main = targets.filter { !$0.isHelper }
            let mac = main.filter(\.buildsForMac)
            let others = main.filter { !$0.buildsForMac }.map { "\($0.name) (\(Self.platformWords($0)))" }
            let skipped = others.isEmpty ? "" : " Not for the Mac: \(others.joined(separator: ", "))."
            if mac.count == 1 {
                chosen = mac[0]
            } else if mac.isEmpty, main.count == 1 {
                // The one app is not for the Mac: the checks below say exactly why.
                chosen = main[0]
            } else {
                throw AddError(mac.isEmpty ? (main.isEmpty ? "\(project) has no macOS app target." : "\(project) has no app target that builds for macOS.\(skipped)")
                    : others.isEmpty ? "Pass --target <name>. App targets in \(project): \(mac.map(\.name).joined(separator: ", "))"
                    : "Pass --target <name>. App targets for macOS in \(project): \(mac.map(\.name).joined(separator: ", ")).\(skipped)")
            }
        }
        if !chosen.buildsForMac {
            if chosen.catalyst {
                throw AddError("\(chosen.name) runs on the Mac through Mac Catalyst (SUPPORTS_MACCATALYST), and ErgonMCP does not build for Mac Catalyst: its context reader (ErgonCore, ContextAppKit.swift) uses AppKit windows, views and documents, which Mac Catalyst does not have. Add macOS to the target's destinations in Xcode (General > Supported Destinations > Mac), or add a macOS app target, then run ergon add again.")
            }
            throw AddError("\(chosen.name) builds for \(Self.platformWords(chosen)). `\(chosen.productName) mcp` runs on macOS only.")
        }
        // The project file and its .xcconfig files did not settle it (a variable, or a setting
        // from somewhere the parser does not read): ask xcodebuild, which resolves it exactly.
        if chosen.deploymentTarget == nil, let resolved = xcodebuildSetting("MACOSX_DEPLOYMENT_TARGET", project: project, target: chosen.name) {
            chosen.deploymentTarget = resolved
        }
        if let deployment = chosen.deploymentTarget, versionLess(deployment, Self.minimumMacOS) {
            throw AddError("\(chosen.name) deploys to macOS \(deployment) (MACOSX_DEPLOYMENT_TARGET), and ErgonMCP needs macOS \(Self.minimumMacOS). Raise the target's deployment target in Xcode, or in the .xcconfig file that sets it, then run ergon add again. A raised target can turn deprecation warnings into errors when the project treats warnings as errors (SWIFT_TREAT_WARNINGS_AS_ERRORS, GCC_TREAT_WARNINGS_AS_ERRORS).")
        }
        if let swift = chosen.swiftVersion, versionLess(swift, "5.0") {
            throw AddError("\(chosen.name) uses Swift \(swift) (SWIFT_VERSION). The generated code needs Swift 5 or later.")
        }
        // A generated .xcodeproj that git does not keep is rebuilt from its spec: an edit to it
        // alone is gone at the next checkout. The spec must name ErgonMCP first.
        if let setup = xcodeGenerator(project: project, target: chosen.name, dependency: dependency), setup.regenerated, !setup.specHasErgon {
            throw AddError("""
            \(project) is generated by \(setup.tool.rawValue) from \(setup.spec), and git does not keep it, so the next generate takes Ergon's changes out again. Add Ergon to the spec first:

            \(setup.specEdits)

            The generated files go in \(chosen.sourceFiles.first.map { ($0 as NSString).deletingLastPathComponent } ?? "the target's folder"), which the target's sources must include. Regenerate the project, then run ergon add again.
            """)
        }
        // The entry is one of the target's own files: main.swift, or a type marked @main.
        var entry: ErgonManifest.EntryInfo?
        let files = chosen.sourceFiles + chosen.synchronizedFolders.flatMap(swiftFiles(in:))
        for file in files where (file as NSString).lastPathComponent == "main.swift" {
            entry = .init(style: .mainSwift, appType: nil, file: file)
            break
        }
        if entry == nil {
            for file in files {
                guard let text = read(file), stampState(text) == .foreign, let type = mainType(in: text) else { continue }
                let attribute = mainAttribute(in: text)
                entry = .init(style: .attribute, appType: type, file: file, attribute: attribute == "main" ? nil : attribute)
                break
            }
        }
        guard let entry else {
            throw AddError("No @main type or main.swift in the Sources of \(chosen.name).")
        }
        let folder = (entry.file as NSString).deletingLastPathComponent
        try checkInside(folder)
        var target = ErgonManifest.TargetInfo(kind: .xcode, name: chosen.name, path: folder, project: project, product: chosen.productName)
        (target.scheme, target.configuration) = try xcodeSchemeAndConfiguration(
            project: project, target: chosen.name, scheme: request.scheme, configuration: request.configuration)
        return ErgonManifest(version: ErgonManifest.currentVersion, app: chosen.productName, clientName: clientConfigName(chosen.productName),
                             target: target, ergon: dependency, entry: entry, actions: [])
    }


    /// The project.pbxproj change for an Xcode app target, or nil for SwiftPM and plain folders.
    func xcodeProjectChange(_ manifest: ErgonManifest, active: Bool, actionsPath: String, entryPath: String,
                            replacedErgonPath: String? = nil) throws
        -> (path: String, text: String, note: String, ownsFrameworksPhase: Bool)?
    {
        guard manifest.target.kind == .xcode, let project = manifest.target.project, let name = manifest.target.name else { return nil }
        let pbxproj = project + "/project.pbxproj"
        guard let text = read(pbxproj) else { throw AddError("\(pbxproj), recorded in ergon.json, is missing.") }
        // The editor works in the project's folder; ergon.json paths are relative to the root.
        let folder = xcodeProjectFolder(project)
        let inProject = { (path: String) in relative(root + "/" + path, to: folder) }
        var generated = [actionsPath]
        if manifest.entry?.style == .attribute { generated.append(entryPath) }
        let edit = XcodeProjectEdit(targetName: name, dependency: manifest.ergon,
                                    files: active ? generated.map(inProject) : [], allGenerated: [actionsPath, entryPath].map(inProject),
                                    ownsFrameworksPhase: manifest.target.addedFrameworksPhase == true, replacedPath: replacedErgonPath)
        let projectName = ((project as NSString).lastPathComponent as NSString).deletingPathExtension
        let edited = try XcodeProjectEditor.apply(edit, to: text, projectFolder: folder, projectName: projectName)
        return (pbxproj, edited.text, active
            ? "Adds the ergon package, links ErgonMCP to \(name), and puts the generated files in its Sources phase."
            : "Takes the ergon package and the generated files out of \(name) because no actions are left.",
            edited.ownsFrameworksPhase)
    }
}
