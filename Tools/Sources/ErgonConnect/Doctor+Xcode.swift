import ErgonAdd
import Foundation

// `ergon doctor` for an Xcode app: the project ergon.json names, its app target, the ErgonMCP
// link, and where `ergon build` puts the app. Read only, like the rest of the doctor.

extension Doctor {
    static let xcodeIDs = ["xcode_project_missing", "xcode_target_missing", "xcode_not_linked", "build_cache_in_project", "build_blocked"]

    static func checkXcode(_ workspace: Workspace, manifest: ErgonManifest) -> [Finding] {
        guard let link = workspace.xcodeLink(manifest) else { return [] }
        let target = manifest.target.name ?? manifest.app
        switch link {
        case .linked:
            return [Finding("xcode_linked", .ok, "Xcode target", "\(target) links ErgonMCP")]
        case .notLinked:
            return [Finding("xcode_not_linked", .failure, "Xcode target", "\(target) does not link ErgonMCP, so the app will not build.",
                            fix: "ergon generate puts the link back.")]
        case let .missingProject(project):
            return [Finding("xcode_project_missing", .failure, "Xcode target", "\(project), named in ergon.json, has no project.pbxproj.",
                            fix: "Restore the project, or run ergon add again from the folder that holds it.")]
        case let .missingTarget(name):
            return [Finding("xcode_target_missing", .failure, "Xcode target", "The project has no app target named \(name).",
                            fix: "Restore the target, or run ergon add <id> --target <app target> again.")]
        }
    }

    /// For an Xcode app: where its builds are kept and how big they are, an older build folder
    /// left inside the project, and what on this Mac would stop `ergon build` before it starts.
    static func checkXcodeBuild(_ workspace: Workspace, manifest: ErgonManifest) -> [Finding] {
        guard manifest.target.kind != .swiftpm, manifest.target.project != nil else { return [] }
        var findings: [Finding] = []
        if let size = workspace.xcodeBuildCacheSize() {
            let text = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            findings.append(Finding("build_cache", .ok, "build cache", "\(workspace.xcodeBuildFolder), \(text); clear with ergon build --clean"))
        }
        let legacy = workspace.root + "/" + Workspace.legacyXcodeBuildFolder
        if FileManager.default.fileExists(atPath: legacy) {
            findings.append(Finding("build_cache_in_project", .warning, "build cache",
                                    "An older Ergon build is in \(legacy), inside the project, where SwiftLint and other tools see it. Builds now go to \(workspace.xcodeBuildFolder).",
                                    fix: "Delete \(legacy). Nothing uses it any more."))
        }
        findings += workspace.xcodePreflight(manifest).map {
            Finding("build_blocked", .warning, "build", $0.problem, fix: $0.fix + " (or build anyway with ergon build --no-preflight)")
        }
        return findings
    }

    /// Where the app is built, and the line that builds it there, for an Xcode app.
    static func xcodeBuilt(_ workspace: Workspace, manifest: ErgonManifest) -> (binary: String, fix: String)? {
        guard let binary = workspace.xcodeBinary(manifest), let command = workspace.xcodeBuildCommand(manifest) else { return nil }
        return (binary, "ergon build, which runs: \(command)")
    }
}
