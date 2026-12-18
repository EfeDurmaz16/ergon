import ErgonScan
import Foundation

// `ergon add` for an Xcode app: the target comes from the .xcodeproj, and the project file gets the
// package, the ErgonMCP product and the generated files. See XcodeProjectEditor.

extension Workspace {
    // MARK: Xcode projects

    /// Where `xcodeBuildCommand` puts the app, inside the project so nothing is shared with Xcode's own builds.
    public static let xcodeBuildFolder = ".build/xcode"

    /// The command that builds an Xcode app target where `xcodeBinary` finds it.
    public func xcodeBuildCommand(_ manifest: ErgonManifest) -> String? {
        guard let project = manifest.target.project, let name = manifest.target.name else { return nil }
        return "xcodebuild -project \(ReportRenderer.shellQuoted(root + "/" + project)) -target \(ReportRenderer.shellQuoted(name)) -configuration Debug COMPILER_INDEX_STORE_ENABLE=NO SYMROOT=\(ReportRenderer.shellQuoted(root + "/" + Self.xcodeBuildFolder)) build"
    }

    /// The executable `xcodeBuildCommand` produces.
    public func xcodeBinary(_ manifest: ErgonManifest) -> String? {
        guard manifest.target.project != nil, let product = manifest.target.product else { return nil }
        return root + "/" + Self.xcodeBuildFolder + "/Debug/\(product).app/Contents/MacOS/\(product)"
    }

    /// The one `.xcodeproj` at the root, if there is one.
    func xcodeProject() throws -> String? {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        let projects = items.filter { $0.hasSuffix(".xcodeproj") }.sorted()
        guard projects.count <= 1 else {
            throw AddError("Found \(projects.joined(separator: ", ")). ergon edits one project; run it from a folder with one .xcodeproj.")
        }
        guard let project = projects.first else { return nil }
        guard read(project + "/project.pbxproj") != nil else {
            throw AddError("\(project) has no project.pbxproj. ergon edits the pbxproj format only.")
        }
        return project
    }

    func xcodeTargets(_ project: String) throws -> [XcodeAppTarget] {
        try XcodeProjectEditor.appTargets(read(project + "/project.pbxproj") ?? "", projectFolder: root)
    }

    /// The lowest macOS ErgonMCP supports. Keep in step with the package's platforms.
    static let minimumMacOS = "14.0"

    func newXcodeManifest(_ request: AddRequest, project: String, dependency: ErgonManifest.Dependency) throws -> ErgonManifest {
        let targets = try xcodeTargets(project)
        let chosen: XcodeAppTarget
        if let name = request.target {
            guard let match = targets.first(where: { $0.name == name }) else {
                throw AddError("\(project) has no app target named \(name). App targets: \(targets.map(\.name).joined(separator: ", "))")
            }
            chosen = match
        } else {
            guard targets.count == 1 else {
                throw AddError(targets.isEmpty ? "\(project) has no macOS app target."
                    : "Pass --target <name>. App targets in \(project): \(targets.map(\.name).joined(separator: ", "))")
            }
            chosen = targets[0]
        }
        if let sdk = chosen.sdk, sdk != "macosx" {
            throw AddError("\(chosen.name) builds for \(sdk). `\(chosen.productName) mcp` runs on macOS only.")
        }
        if let deployment = chosen.deploymentTarget, versionLess(deployment, Self.minimumMacOS) {
            throw AddError("\(chosen.name) deploys to macOS \(deployment) (MACOSX_DEPLOYMENT_TARGET), and ErgonMCP needs macOS \(Self.minimumMacOS). Raise the target's deployment target in Xcode, then run ergon add again.")
        }
        if let swift = chosen.swiftVersion, versionLess(swift, "5.0") {
            throw AddError("\(chosen.name) uses Swift \(swift) (SWIFT_VERSION). The generated code needs Swift 5 or later.")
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
        let target = ErgonManifest.TargetInfo(kind: .xcode, name: chosen.name, path: folder, project: project, product: chosen.productName)
        return ErgonManifest(version: ErgonManifest.currentVersion, app: chosen.productName, clientName: clientConfigName(chosen.productName),
                             target: target, ergon: dependency, entry: entry, actions: [])
    }


    /// The project.pbxproj change for an Xcode app target, or nil for SwiftPM and plain folders.
    func xcodeProjectChange(_ manifest: ErgonManifest, active: Bool, actionsPath: String, entryPath: String) throws
        -> (path: String, text: String, note: String)?
    {
        guard manifest.target.kind == .xcode, let project = manifest.target.project, let name = manifest.target.name else { return nil }
        let pbxproj = project + "/project.pbxproj"
        guard let text = read(pbxproj) else { throw AddError("\(pbxproj), recorded in ergon.json, is missing.") }
        var generated = [actionsPath]
        if manifest.entry?.style == .attribute { generated.append(entryPath) }
        let edit = XcodeProjectEdit(targetName: name, dependency: manifest.ergon,
                                    files: active ? generated : [], allGenerated: [actionsPath, entryPath])
        let projectName = ((project as NSString).lastPathComponent as NSString).deletingPathExtension
        let edited = try XcodeProjectEditor.apply(edit, to: text, projectFolder: root, projectName: projectName)
        return (pbxproj, edited, active
            ? "Adds the ergon package, links ErgonMCP to \(name), and puts the generated files in its Sources phase."
            : "Takes the ergon package and the generated files out of \(name) because no actions are left.")
    }
}
