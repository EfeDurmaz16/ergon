import Foundation
import PathKit
import XcodeProj

// Edits to an Xcode project's project.pbxproj, done with tuist/XcodeProj. XcodeProj reads and
// writes the whole file; a project it did not change comes back byte for byte (checked on Maccy
// and LocalizationEditor), so the diff shows only what ergon adds. Only project.pbxproj is
// written: schemes and user data are left alone.

/// One application target of an Xcode project, as `ergon add` needs it.
struct XcodeAppTarget: Equatable {
    var name: String
    /// The executable inside `<productName>.app/Contents/MacOS`.
    var productName: String
    /// The lowest `MACOSX_DEPLOYMENT_TARGET` over the target's configurations, or the project's.
    var deploymentTarget: String?
    var swiftVersion: String?
    var sdk: String?
    /// Swift files in the target's Sources phase, relative to the project's folder.
    var sourceFiles: [String]
    /// Folders Xcode keeps in sync with the target (Xcode 16 folders), relative to the project's folder.
    var synchronizedFolders: [String]
    /// Another app target depends on this one: a login item or helper app it embeds.
    var isHelper = false
    /// SUPPORTED_PLATFORMS, split: ["iphoneos", "iphonesimulator", "macosx"] for a multiplatform target.
    var supportedPlatforms: [String] = []
    /// SUPPORTS_MACCATALYST = YES: an iPad app that also runs on the Mac through Mac Catalyst.
    var catalyst = false

    /// Builds a native macOS app: its SDK is macosx, or macosx is one of its platforms.
    var buildsForMac: Bool { sdk == nil || sdk == "macosx" || supportedPlatforms.contains("macosx") }
    /// Builds for macOS and for other platforms, so the build line must name macOS.
    var multiplatform: Bool { buildsForMac && (sdk == "auto" || supportedPlatforms.contains { $0 != "macosx" }) }
}

/// What ergon wants in the project: the ErgonMCP product on one target, and the generated files
/// in its Sources phase. `files` empty means "take everything ergon added out again".
struct XcodeProjectEdit {
    var targetName: String
    var dependency: ErgonManifest.Dependency
    /// Generated Swift files, relative to the project's folder.
    var files: [String]
    /// Generated files that may exist from an earlier run and must go when they are not in `files`.
    var allGenerated: [String]
    /// The target's Frameworks phase was added by ergon (XcodeGen leaves it out when nothing is
    /// linked), so taking ErgonMCP out takes the phase out too.
    var ownsFrameworksPhase = false
    /// The local checkout the project used until now, when `dependency` replaces it. Its
    /// reference goes even when the folder is gone and has another name than the repository.
    var replacedPath: String?
}

/// The edited project text, and whether ergon now owns the target's Frameworks phase.
struct XcodeProjectEdited {
    var text: String
    var ownsFrameworksPhase: Bool
}

enum XcodeProjectEditor {
    static let product = "ErgonMCP"

    static func parse(_ text: String) throws -> PBXProj {
        do { return try PBXProj(data: Data(text.utf8)) } catch {
            throw AddError("project.pbxproj could not be read: \(error). Open the project in Xcode once and save it, then run ergon again.")
        }
    }

    static func render(_ project: PBXProj) throws -> String {
        guard let data = try project.dataRepresentation() else { throw AddError("project.pbxproj could not be written.") }
        return String(decoding: data, as: UTF8.self)
    }

    /// Application targets, in project order.
    static func appTargets(_ text: String, projectFolder: String) throws -> [XcodeAppTarget] {
        let project = try parse(text)
        guard let root = try project.rootProject() else { throw AddError("project.pbxproj has no root project.") }
        let sourceRoot = Path(projectFolder)
        let apps = root.targets.filter { ($0 as? PBXNativeTarget)?.productType == .application }
        let helpers = Set(apps.flatMap { $0.dependencies.compactMap { $0.target?.name } })
        return try root.targets.compactMap { target -> XcodeAppTarget? in
            guard let native = target as? PBXNativeTarget, native.productType == .application else { return nil }
            // Per configuration, the way Xcode layers them: the target's settings, then the
            // target's .xcconfig, then the project's settings, then the project's .xcconfig.
            // IINA and AltTab set the deployment target in an .xcconfig only.
            func setting(_ key: String) -> [String] {
                let projectConfigurations = root.buildConfigurationList.buildConfigurations
                let configurations = native.buildConfigurationList?.buildConfigurations ?? []
                let values = configurations.compactMap { configuration -> String? in
                    let project = projectConfigurations.first { $0.name == configuration.name }
                    return value(key, in: configuration, sourceRoot: sourceRoot)
                        ?? project.flatMap { value(key, in: $0, sourceRoot: sourceRoot) }
                }
                if !values.isEmpty || !configurations.isEmpty { return values }
                return projectConfigurations.compactMap { value(key, in: $0, sourceRoot: sourceRoot) }
            }
            let deployment = setting("MACOSX_DEPLOYMENT_TARGET").filter { !$0.contains("$") }.min { versionLess($0, $1) }
            let swift = setting("SWIFT_VERSION").filter { !$0.contains("$") }.min { versionLess($0, $1) }
            var files: [String] = []
            for file in try native.sourcesBuildPhase()?.files ?? [] {
                guard let element = file.file, let full = try element.fullPath(sourceRoot: sourceRoot) else { continue }
                if full.extension == "swift" { files.append(relative(full.string, to: projectFolder)) }
            }
            let folders = try (native.fileSystemSynchronizedGroups ?? []).compactMap {
                try $0.fullPath(sourceRoot: sourceRoot).map { relative($0.string, to: projectFolder) }
            }
            let productName = setting("PRODUCT_NAME").first { !$0.contains("$") } ?? native.name
            return XcodeAppTarget(
                name: native.name, productName: productName, deploymentTarget: deployment, swiftVersion: swift,
                sdk: setting("SDKROOT").first, sourceFiles: files, synchronizedFolders: folders, isHelper: helpers.contains(native.name),
                supportedPlatforms: (setting("SUPPORTED_PLATFORMS").first ?? "").split(separator: " ").map(String.init),
                catalyst: setting("SUPPORTS_MACCATALYST").first == "YES")
        }
    }

    /// `key` in one build configuration: its own settings, else its base .xcconfig. A value that
    /// only says `$(inherited)` falls through to the next layer.
    private static func value(_ key: String, in configuration: XCBuildConfiguration, sourceRoot: Path) -> String? {
        if let own = configuration.buildSettings["\(key)[sdk=macosx*]"]?.stringValue ?? configuration.buildSettings[key]?.stringValue,
           own.trimmingCharacters(in: .whitespaces) != "$(inherited)" { return own }
        guard let file = configuration.baseConfiguration, let path = try? file.fullPath(sourceRoot: sourceRoot) else { return nil }
        var seen: Set<String> = []
        return xcconfigValue(key, at: path.string, seen: &seen)
    }

    /// The last assignment of `key` in an .xcconfig and the files it includes, as xcodebuild
    /// reads it: `KEY = value` or `KEY[sdk=macosx*] = value`, `#include "other.xcconfig"`,
    /// `#include?` for a file that may be missing, and `//` comments.
    static func xcconfigValue(_ key: String, at path: String, seen: inout Set<String>) -> String? {
        let standard = (path as NSString).standardizingPath
        guard seen.insert(standard).inserted, let text = try? String(contentsOfFile: standard, encoding: .utf8) else { return nil }
        var result: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = String(raw)
            if let comment = line.range(of: "//") { line = String(line[..<comment.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#include") {
                guard let open = line.firstIndex(of: "\""), let close = line.lastIndex(of: "\""), open < close else { continue }
                let name = String(line[line.index(after: open)..<close])
                let included = name.hasPrefix("/") ? name : ((standard as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
                if let value = xcconfigValue(key, at: included, seen: &seen) { result = value }
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard name == key || name == key + "[sdk=macosx*]" else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t;"))
            if value != "$(inherited)" { result = value }
        }
        return result
    }

    /// The Swift module of each Swift file that a framework or library target of the project
    /// compiles, by path relative to `projectFolder`. App targets are left out: their files are
    /// in the app's own module.
    static func libraryModules(_ text: String, projectFolder: String) throws -> [String: String] {
        let project = try parse(text)
        guard let root = try project.rootProject() else { throw AddError("project.pbxproj has no root project.") }
        let sourceRoot = Path(projectFolder)
        let libraries: Set<PBXProductType> = [.framework, .staticFramework, .staticLibrary, .dynamicLibrary]
        var modules: [String: String] = [:]
        for case let native as PBXNativeTarget in root.targets {
            guard let type = native.productType, libraries.contains(type) else { continue }
            func setting(_ key: String) -> String? {
                (native.buildConfigurationList?.buildConfigurations ?? []).lazy
                    .compactMap { $0.buildSettings[key]?.stringValue }.first { !$0.isEmpty && !$0.contains("$") }
            }
            let name = setting("PRODUCT_MODULE_NAME") ?? setting("PRODUCT_NAME") ?? native.name
            let module = String(name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
            for file in try native.sourcesBuildPhase()?.files ?? [] {
                guard let element = file.file, let full = try element.fullPath(sourceRoot: sourceRoot),
                      full.extension == "swift" else { continue }
                modules[relative(full.string, to: projectFolder)] = module
            }
            // An Xcode 16 folder target compiles every file below the folder: the key ends in "/".
            for group in native.fileSystemSynchronizedGroups ?? [] {
                guard let full = try group.fullPath(sourceRoot: sourceRoot) else { continue }
                modules[relative(full.string, to: projectFolder) + "/"] = module
            }
        }
        return modules
    }

    /// The build configurations of the project, such as Debug and Release, sorted.
    static func configurations(_ text: String) throws -> [String] {
        let project = try parse(text)
        guard let root = try project.rootProject() else { throw AddError("project.pbxproj has no root project.") }
        return root.buildConfigurationList.buildConfigurations.map(\.name).sorted()
    }

    /// Whether the target links the ErgonMCP product in its Frameworks phase. nil: no such app target.
    static func linksErgon(_ text: String, target name: String) throws -> Bool? {
        let project = try parse(text)
        guard let root = try project.rootProject(),
              let target = root.targets.first(where: { $0.name == name }) as? PBXNativeTarget else { return nil }
        let linked = try target.frameworksBuildPhase()?.files ?? []
        return linked.contains { $0.product?.productName == product }
    }

    /// What decides how an app target signs: its team, the frameworks it embeds, its bundle id.
    struct Signing: Equatable {
        var team: String?
        var embeddedFrameworks: [String]
        var bundleID: String?
        /// `ENABLE_APP_SANDBOX`, as written.
        var sandboxSetting: String?
        /// `CODE_SIGN_ENTITLEMENTS`, relative to the project's folder.
        var entitlements: String?
        /// SwiftPM identities of the remote packages whose products the target links. One can
        /// ship a binary framework (Sparkle does), which shows only once the package is resolved.
        var remotePackages: [String] = []
        /// `PRODUCT_BUNDLE_IDENTIFIER` of every other target, as written, by target name.
        var otherBundleIDs: [String: String] = [:]
        /// `CODE_SIGN_IDENTITY` (or its `[sdk=macosx*]` form), as written.
        var identity: String?
        /// `PROVISIONING_PROFILE_SPECIFIER` or `PROVISIONING_PROFILE`, as written.
        var profile: String?
    }

    static func signing(_ text: String, target name: String) throws -> Signing {
        let project = try parse(text)
        guard let root = try project.rootProject(),
              let target = root.targets.first(where: { $0.name == name }) as? PBXNativeTarget else {
            throw AddError("The Xcode project has no app target named \(name).")
        }
        let target_: PBXTarget = target
        func setting(_ key: String, of target: PBXTarget? = nil) -> String? {
            let target = target ?? target_
            let configurations = [target.buildConfigurationList?.buildConfigurations ?? [], root.buildConfigurationList.buildConfigurations]
            for list in configurations {
                // Debug first: that is the configuration ergon builds.
                let sorted = list.sorted { ($0.name == "Debug" ? 0 : 1) < ($1.name == "Debug" ? 0 : 1) }
                if let value = sorted.lazy.compactMap({ $0.buildSettings[key]?.stringValue }).first(where: { !$0.isEmpty }) { return value }
            }
            return nil
        }
        var embedded: [String] = []
        // Products the project builds itself, such as Stats' Disk.framework.
        let built = Set(root.targets.compactMap { ($0 as? PBXNativeTarget)?.product?.path })
        for phase in target.buildPhases {
            guard let copy = phase as? PBXCopyFilesBuildPhase, copy.dstSubfolderSpec == .frameworks else { continue }
            for file in copy.files ?? [] {
                // A framework this project, the workspace or a package builds from source is signed
                // with the app, so it loads. Only a binary that someone else signed does not: a
                // .framework or .xcframework file in the repository. Package binary targets are
                // found once resolved (remotePackages).
                guard file.product == nil, let element = file.file, !(element is PBXReferenceProxy),
                      element.sourceTree != .buildProductsDir, let path = element.path ?? element.name else { continue }
                let name = (path as NSString).lastPathComponent
                if !built.contains(name) { embedded.append(name) }
            }
        }
        let team = setting("DEVELOPMENT_TEAM").flatMap { $0.contains("$") ? nil : $0 }
        var remote: [String] = []
        for dependency in target.packageProductDependencies ?? [] {
            guard let url = dependency.package?.repositoryURL else { continue }
            let identity = remoteIdentity(url)
            if !remote.contains(identity) { remote.append(identity) }
        }
        return Signing(team: team, embeddedFrameworks: embedded, bundleID: setting("PRODUCT_BUNDLE_IDENTIFIER"),
                       sandboxSetting: setting("ENABLE_APP_SANDBOX"), entitlements: setting("CODE_SIGN_ENTITLEMENTS"),
                       remotePackages: remote,
                       otherBundleIDs: Dictionary(root.targets.filter { $0 !== target }.compactMap { other in
                           setting("PRODUCT_BUNDLE_IDENTIFIER", of: other).map { (other.name, $0) }
                       }, uniquingKeysWith: { first, _ in first }),
                       identity: setting("CODE_SIGN_IDENTITY[sdk=macosx*]") ?? setting("CODE_SIGN_IDENTITY"),
                       profile: setting("PROVISIONING_PROFILE_SPECIFIER") ?? setting("PROVISIONING_PROFILE"))
    }

    /// The project text with `edit` applied. Pure and idempotent: applying it to its own output
    /// returns the same text.
    static func apply(_ edit: XcodeProjectEdit, to text: String, projectFolder: String, projectName: String) throws -> XcodeProjectEdited {
        let project = try parse(text)
        guard let root = try project.rootProject() else { throw AddError("project.pbxproj has no root project.") }
        // XcodeProj takes the name from the .xcodeproj folder; it appears in comments only.
        root.name = projectName
        guard let target = root.targets.first(where: { $0.name == edit.targetName }) as? PBXNativeTarget else {
            throw AddError("The Xcode project has no app target named \(edit.targetName).")
        }
        let sourceRoot = Path(projectFolder)
        let active = !edit.files.isEmpty
        var ownsFrameworksPhase = edit.ownsFrameworksPhase
        /// The target's Frameworks phase, added after its Sources phase when there is none.
        func frameworksPhase() throws -> PBXFrameworksBuildPhase {
            if let phase = try target.frameworksBuildPhase() { return phase }
            let phase = PBXFrameworksBuildPhase(files: [])
            project.add(object: phase)
            let after = target.buildPhases.firstIndex { $0 is PBXSourcesBuildPhase }.map { $0 + 1 } ?? target.buildPhases.count
            target.buildPhases.insert(phase, at: after)
            ownsFrameworksPhase = true
            return phase
        }

        // 1. The package and the ErgonMCP product on the target.
        let existing = (target.packageProductDependencies ?? []).filter { $0.productName == product }
        if active {
            guard edit.dependency.path != nil || edit.dependency.url != nil else { throw AddError("ergon.json has no ergon path or URL.") }
            let dependency: XCSwiftPackageProductDependency
            if let found = existing.first {
                dependency = found
            } else {
                dependency = XCSwiftPackageProductDependency(productName: product)
                project.add(object: dependency)
                if target.packageProductDependencies == nil { target.packageProductDependencies = [] }
                target.packageProductDependencies?.append(dependency)
            }
            // The package reference follows ergon.json: local or remote, URL, version or branch.
            syncPackage(dependency, edit.dependency, project, root, projectFolder: projectFolder, replacedPath: edit.replacedPath)
            // Linked, also after the line was removed by hand. An unlinked build file still in
            // the project is reused, so its id stays.
            let frameworks = try frameworksPhase()
            if !(frameworks.files ?? []).contains(where: { $0.product === dependency }) {
                let buildFile = project.buildFiles.first { $0.product === dependency } ?? PBXBuildFile(product: dependency)
                if !project.buildFiles.contains(where: { $0 === buildFile }) { project.add(object: buildFile) }
                if frameworks.files == nil { frameworks.files = [] }
                frameworks.files?.append(buildFile)
            }
        } else {
            for dependency in existing {
                target.packageProductDependencies?.removeAll { $0 === dependency }
                for phase in target.buildPhases {
                    for file in phase.files ?? [] where file.product === dependency {
                        phase.files?.removeAll { $0 === file }
                        project.delete(object: file)
                    }
                }
                project.delete(object: dependency)
            }
            if !existing.isEmpty { removeUnusedPackages(project, root, path: edit.dependency.path, url: edit.dependency.url, projectFolder: projectFolder) }
            if ownsFrameworksPhase, let phase = try target.frameworksBuildPhase(), (phase.files ?? []).isEmpty {
                target.buildPhases.removeAll { $0 === phase }
                project.delete(object: phase)
                ownsFrameworksPhase = false
            }
        }

        // 2. Generated files in the Sources phase, next to the file they replace @main in.
        let synchronized = try (target.fileSystemSynchronizedGroups ?? []).compactMap { try $0.fullPath(sourceRoot: sourceRoot)?.string }
        guard let sources = try target.sourcesBuildPhase() else {
            throw AddError("\(edit.targetName) has no Sources build phase.")
        }
        for file in edit.allGenerated {
            let full = (sourceRoot + Path(file)).string
            let inSync = synchronized.contains { full.hasPrefix($0 + "/") }
            // A reference outside every group has no full path; it cannot be one of ergon's.
            let reference = project.fileReferences.first { (try? $0.fullPath(sourceRoot: sourceRoot))??.string == full }
            let wanted = edit.files.contains(file)
            if wanted, !inSync {
                let fileReference: PBXFileReference
                if let reference {
                    fileReference = reference
                } else {
                    let folder = (full as NSString).deletingLastPathComponent
                    guard let group = try groupFor(folder: folder, project: project, sourceRoot: sourceRoot) else {
                        throw AddError("No group in the Xcode project holds \(relative(folder, to: projectFolder)). Add the folder to the project in Xcode first.")
                    }
                    // The group's folder is the file's folder, so the path is the file name.
                    fileReference = PBXFileReference(
                        sourceTree: .group, lastKnownFileType: "sourcecode.swift", path: (full as NSString).lastPathComponent)
                    project.add(object: fileReference)
                    group.children.append(fileReference)
                }
                if !(sources.files ?? []).contains(where: { $0.file === fileReference }) {
                    let buildFile = PBXBuildFile(file: fileReference)
                    project.add(object: buildFile)
                    if sources.files == nil { sources.files = [] }
                    sources.files?.append(buildFile)
                }
            } else if !wanted, let reference {
                for buildFile in sources.files ?? [] where buildFile.file === reference {
                    sources.files?.removeAll { $0 === buildFile }
                    project.delete(object: buildFile)
                }
                for group in project.groups where group.children.contains(where: { $0 === reference }) {
                    group.children.removeAll { $0 === reference }
                }
                project.delete(object: reference)
            }
        }
        return XcodeProjectEdited(text: keepUntouched(text, in: try render(project)), ownsFrameworksPhase: ownsFrameworksPhase)
    }

    /// The project with one Swift file added to, or taken out of, `targetName`'s Sources phase:
    /// a file reference in the group of the file's folder, a build file, the phase entry. Nil
    /// when nothing changes: already there (or already gone), or a synchronized folder of the
    /// target covers the file. Objects it does not touch keep their bytes.
    static func editSource(_ file: String, in text: String, targetName: String, add: Bool, projectFolder: String, projectName: String) throws -> String? {
        let project = try parse(text)
        guard let root = try project.rootProject() else { throw AddError("project.pbxproj has no root project.") }
        root.name = projectName
        guard let target = root.targets.first(where: { $0.name == targetName }) as? PBXNativeTarget else {
            throw AddError("The Xcode project has no target named \(targetName).")
        }
        let sourceRoot = Path(projectFolder)
        let full = (sourceRoot + Path(file)).string
        let synchronized = try (target.fileSystemSynchronizedGroups ?? []).compactMap { try $0.fullPath(sourceRoot: sourceRoot)?.string }
        if synchronized.contains(where: { full.hasPrefix($0 + "/") }) { return nil }
        guard let sources = try target.sourcesBuildPhase() else { throw AddError("\(targetName) has no Sources build phase.") }
        let reference = project.fileReferences.first { (try? $0.fullPath(sourceRoot: sourceRoot))??.string == full }
        if add {
            if let reference, (sources.files ?? []).contains(where: { $0.file === reference }) { return nil }
            let fileReference: PBXFileReference
            if let reference {
                fileReference = reference
            } else {
                let folder = (full as NSString).deletingLastPathComponent
                guard let group = try groupFor(folder: folder, project: project, sourceRoot: sourceRoot) else {
                    throw AddError("No group in the Xcode project holds \(relative(folder, to: projectFolder)). Add the folder to the project in Xcode first.")
                }
                fileReference = PBXFileReference(sourceTree: .group, lastKnownFileType: "sourcecode.swift", path: (full as NSString).lastPathComponent)
                project.add(object: fileReference)
                group.children.append(fileReference)
            }
            let buildFile = PBXBuildFile(file: fileReference)
            project.add(object: buildFile)
            if sources.files == nil { sources.files = [] }
            sources.files?.append(buildFile)
        } else {
            guard let reference else { return nil }
            for buildFile in project.buildFiles where buildFile.file === reference {
                for phase in project.sourcesBuildPhases { phase.files?.removeAll { $0 === buildFile } }
                project.delete(object: buildFile)
            }
            for group in project.groups where group.children.contains(where: { $0 === reference }) {
                group.children.removeAll { $0 === reference }
            }
            project.delete(object: reference)
        }
        return keepUntouched(text, in: try render(project))
    }

    /// `rendered` with every object that ergon did not change written as `original` had it.
    /// XcodeProj writes some objects in another layout than Xcode (Xcode 16 writes a
    /// PBXFileSystemSynchronizedRootGroup on one line), and an object that only moved to another
    /// layout must stay byte for byte the developer's.
    static func keepUntouched(_ original: String, in rendered: String) -> String {
        let before = objects(original)
        guard !before.isEmpty else { return rendered }
        var lines: [Substring] = []
        var pending: [Substring] = []
        var id: Substring?
        func flush() {
            let block = pending.joined(separator: "\n")
            if let id, let old = before[id], squeezed(old) == squeezed(block) { lines.append(Substring(old)) } else { lines += pending }
            pending = []
        }
        for line in rendered.split(separator: "\n", omittingEmptySubsequences: false) {
            if id == nil, let start = objectStart(line) {
                id = start
                pending = [line]
                if line.hasSuffix("};") { flush(); id = nil }
            } else if id != nil {
                pending.append(line)
                if line == "\t\t};" { flush(); id = nil }
            } else {
                lines.append(line)
            }
        }
        if id != nil { lines += pending }
        return lines.joined(separator: "\n")
    }

    /// Object blocks at the top level of `objects`, by id: `\t\t<id> /* ... */ = {` to its `\t\t};`, or one line.
    private static func objects(_ text: String) -> [Substring: String] {
        var result: [Substring: String] = [:]
        var pending: [Substring] = []
        var id: Substring?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if id == nil, let start = objectStart(line) {
                if line.hasSuffix("};") { result[start] = String(line) } else { id = start; pending = [line] }
            } else if let current = id {
                pending.append(line)
                if line == "\t\t};" { result[current] = pending.joined(separator: "\n"); id = nil }
            }
        }
        return result
    }

    /// The id of a line that starts an object, such as `\t\tAB12 /* Kit */ = {`.
    private static func objectStart(_ line: Substring) -> Substring? {
        guard line.hasPrefix("\t\t"), !line.hasPrefix("\t\t\t"), line.contains(" = {") else { return nil }
        let id = line.dropFirst(2).prefix { $0.isLetter || $0.isNumber }
        return id.count >= 8 ? id : nil
    }

    private static func squeezed(_ text: some StringProtocol) -> String { String(text.filter { !$0.isWhitespace }) }

    /// Makes the project's ergon package reference the one ergon.json names, in place where it
    /// can (so ids stay), and attaches the ErgonMCP product to it. A local package's product has
    /// no `package`: Xcode resolves it by name.
    private static func syncPackage(_ dependency: XCSwiftPackageProductDependency, _ wanted: ErgonManifest.Dependency,
                                    _ project: PBXProj, _ root: PBXProject, projectFolder: String, replacedPath: String? = nil) {
        func drop(_ reference: XCRemoteSwiftPackageReference) {
            let used = project.nativeTargets.contains { ($0.packageProductDependencies ?? []).contains { $0 !== dependency && $0.package === reference } }
            guard !used else { return }
            root.remotePackages.removeAll { $0 === reference }
            project.delete(object: reference)
        }
        if let path = wanted.path {
            if let remote = dependency.package {
                dependency.package = nil
                drop(remote)
            }
            let relativePath = relative(path, to: projectFolder)
            let locals = root.localPackages.filter { isErgonCheckout($0, path: path, projectFolder: projectFolder) }
            if let current = locals.first(where: { $0.relativePath == relativePath }) ?? locals.first {
                current.relativePath = relativePath
            } else {
                let reference = XCLocalSwiftPackageReference(relativePath: relativePath)
                project.add(object: reference)
                root.localPackages.append(reference)
            }
        } else if let url = wanted.url {
            let identity = remoteIdentity(url)
            for reference in root.localPackages where isErgonLocal(reference, identity: identity, projectFolder: projectFolder)
                || replacedPath.map({ isErgonCheckout(reference, path: $0, projectFolder: projectFolder) }) == true {
                root.localPackages.removeAll { $0 === reference }
                project.delete(object: reference)
            }
            let requirement: XCRemoteSwiftPackageReference.VersionRequirement = wanted.branch.map { .branch($0) }
                ?? .upToNextMajorVersion(wanted.from ?? "0.1.0")
            let reference: XCRemoteSwiftPackageReference
            if let current = dependency.package ?? root.remotePackages.first(where: { $0.repositoryURL == url }) {
                reference = current
                if reference.repositoryURL != url { reference.repositoryURL = url }
                if reference.versionRequirement != requirement { reference.versionRequirement = requirement }
            } else {
                reference = XCRemoteSwiftPackageReference(repositoryURL: url, versionRequirement: requirement)
                project.add(object: reference)
            }
            if !root.remotePackages.contains(where: { $0 === reference }) { root.remotePackages.append(reference) }
            if dependency.package !== reference { dependency.package = reference }
        }
    }

    /// A local package that is an ergon checkout, when ergon.json names a URL: it holds
    /// `Sources/ErgonMCP`, or it points nowhere and has the URL's identity.
    private static func isErgonLocal(_ reference: XCLocalSwiftPackageReference, identity: String, projectFolder: String) -> Bool {
        let resolved = reference.relativePath.hasPrefix("/") ? reference.relativePath
            : (projectFolder as NSString).appendingPathComponent(reference.relativePath)
        let folder = (resolved as NSString).standardizingPath
        if FileManager.default.fileExists(atPath: folder + "/Sources/ErgonMCP") { return true }
        return !FileManager.default.fileExists(atPath: folder) && packageIdentity(reference.relativePath) == identity
    }

    /// Drops the Ergon package reference when no target uses one of its products any more.
    private static func removeUnusedPackages(_ project: PBXProj, _ root: PBXProject, path: String?, url: String?, projectFolder: String) {
        let stillUsed = project.nativeTargets.contains { ($0.packageProductDependencies ?? []).contains { $0.productName == product } }
        guard !stillUsed else { return }
        if let path {
            for reference in root.localPackages where isErgonCheckout(reference, path: path, projectFolder: projectFolder) {
                root.localPackages.removeAll { $0 === reference }
                project.delete(object: reference)
            }
        }
        if let url {
            for reference in root.remotePackages where reference.repositoryURL == url {
                root.remotePackages.removeAll { $0 === reference }
                project.delete(object: reference)
            }
        }
    }

    /// Whether a local package is the ergon checkout: the recorded path; after the project or the
    /// checkout moved, any folder that holds `Sources/ErgonMCP`; and when the reference points
    /// nowhere any more, its package identity (the folder name, as SwiftPM sees it), which is
    /// all that is left to go by.
    private static func isErgonCheckout(_ reference: XCLocalSwiftPackageReference, path: String, projectFolder: String) -> Bool {
        if reference.relativePath == relative(path, to: projectFolder) { return true }
        let resolved = reference.relativePath.hasPrefix("/") ? reference.relativePath
            : (projectFolder as NSString).appendingPathComponent(reference.relativePath)
        let folder = (resolved as NSString).standardizingPath
        if FileManager.default.fileExists(atPath: folder + "/Sources/ErgonMCP") { return true }
        guard !FileManager.default.fileExists(atPath: folder) else { return false }
        return packageIdentity(reference.relativePath) == packageIdentity(path)
    }

    /// SwiftPM's identity for a package URL: the last path component without `.git`, lowercased.
    static func remoteIdentity(_ url: String) -> String {
        var last = url.split(separator: "/").last.map(String.init) ?? url
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last.lowercased()
    }

    /// SwiftPM's identity for a local package: its folder name, lowercased.
    static func packageIdentity(_ path: String) -> String {
        ((path as NSString).standardizingPath as NSString).lastPathComponent.lowercased()
    }

    /// The group whose folder is `folder`, preferring the deepest match.
    private static func groupFor(folder: String, project: PBXProj, sourceRoot: Path) throws -> PBXGroup? {
        try project.groups.first { try $0.fullPath(sourceRoot: sourceRoot)?.string == folder && $0.path != nil }
            ?? project.groups.first { try $0.fullPath(sourceRoot: sourceRoot)?.string == folder }
    }
}

/// `a < b` for dotted versions such as 10.13 and 14.0.
func versionLess(_ a: String, _ b: String) -> Bool {
    let left = a.split(separator: ".").map { Int($0) ?? 0 }
    let right = b.split(separator: ".").map { Int($0) ?? 0 }
    for index in 0..<max(left.count, right.count) {
        let l = index < left.count ? left[index] : 0
        let r = index < right.count ? right[index] : 0
        if l != r { return l < r }
    }
    return false
}

/// `path` relative to the folder `base`. Both must be absolute or both relative to the same folder.
/// Works on the text only: `.` and `..` are folded, links are not followed (standardizingPath
/// would drop /private from a path that exists and keep it on one that does not).
func relative(_ path: String, to base: String) -> String {
    func components(_ path: String) -> [Substring] {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        return parts
    }
    let target = components(path)
    let from = components(base)
    var common = 0
    while common < target.count, common < from.count, target[common] == from[common] { common += 1 }
    let up = Array(repeating: "..", count: from.count - common)
    let parts = up + target[common...].map(String.init)
    return parts.isEmpty ? "." : parts.joined(separator: "/")
}
