import Foundation

/// A project whose .xcodeproj is written by a generator from a spec: XcodeGen (project.yml) or
/// Tuist (Project.swift). Ergon edits the .xcodeproj, so the next `xcodegen generate` or
/// `tuist generate` takes its package and its files back out unless the spec has them too.
public struct XcodeGeneratorSetup: Equatable, Sendable {
    public enum Tool: String, Sendable { case xcodegen = "XcodeGen", tuist = "Tuist" }
    public var tool: Tool
    /// The spec, relative to the workspace root.
    public var spec: String
    /// git does not track the .xcodeproj (ignored or never added): it is rebuilt from the spec on
    /// every checkout, so an edit to it alone is lost.
    public var regenerated: Bool
    /// The project is in a git work tree, so `regenerated` was read from git.
    public var inGit: Bool
    /// The spec already names ErgonMCP.
    public var specHasErgon: Bool
    /// What to add to the spec, in its own syntax.
    public var specEdits: String
}

extension Workspace {
    /// The generator that writes `project`, when its spec sits next to the .xcodeproj and names
    /// `target`. Nil for a hand-kept project, and for a spec that describes other targets.
    ///
    /// Whether the .xcodeproj is regenerated is read from git only. A project outside git (as
    /// the test fixtures are, which XcodeGen wrote once) cannot be told apart, so `ergon add`
    /// neither stops nor warns for it.
    public func xcodeGenerator(project: String, target: String, dependency: ErgonManifest.Dependency) -> XcodeGeneratorSetup? {
        let folder = (project as NSString).deletingLastPathComponent
        let prefix = folder.isEmpty ? "" : folder + "/"
        let manager = FileManager.default
        let (inGit, regenerated) = Self.gitTracking(root + "/" + project + "/project.pbxproj")
        let ergonPath = dependency.path.map { relative($0.hasPrefix("/") ? $0 : root + "/" + $0, to: root + "/" + prefix) }

        for name in ["project.yml", "project.yaml"] where manager.fileExists(atPath: root + "/" + prefix + name) {
            guard let text = read(prefix + name), Self.yamlTargets(text).contains(target) else { continue }
            let package: String
            if let ergonPath {
                package = "    path: \(ergonPath)"
            } else {
                package = "    url: \(dependency.url ?? "https://github.com/EfeDurmaz16/ergon")\n" + (dependency.branch.map { "    branch: \($0)" } ?? "    from: \(dependency.from ?? "0.1.0")")
            }
            let edits = """
            packages:
              Ergon:
            \(package)
            targets:
              \(target):
                dependencies:
                  - package: Ergon
                    product: ErgonMCP
            """
            return XcodeGeneratorSetup(tool: .xcodegen, spec: prefix + name, regenerated: regenerated, inGit: inGit,
                                       specHasErgon: text.contains("ErgonMCP"), specEdits: edits)
        }

        let tuist = prefix + "Project.swift"
        if manager.fileExists(atPath: root + "/" + tuist), let text = read(tuist), text.contains("ProjectDescription"),
           text.contains("\"\(target)\"") {
            let edits: String
            if manager.fileExists(atPath: root + "/" + prefix + "Tuist/Package.swift") {
                let package = ergonPath.map { ".package(path: \"\($0)\")" } ?? ".package(url: \"\(dependency.url ?? "https://github.com/EfeDurmaz16/ergon")\", \(dependency.branch.map { "branch: \"\($0)\"" } ?? "from: \"\(dependency.from ?? "0.1.0")\""))"
                edits = """
                In Tuist/Package.swift, dependencies: [\(package)]
                In Project.swift, target "\(target)": dependencies: [.external(name: "ErgonMCP")]
                Then: tuist install && tuist generate
                """
            } else {
                let package = ergonPath.map { ".local(path: \"\($0)\")" } ?? ".remote(url: \"\(dependency.url ?? "https://github.com/EfeDurmaz16/ergon")\", requirement: \(dependency.branch.map { ".branch(\"\($0)\")" } ?? ".upToNextMajor(from: \"\(dependency.from ?? "0.1.0")\")"))"
                edits = """
                In Project.swift, Project(packages: [\(package)])
                and target "\(target)": dependencies: [.package(product: "ErgonMCP")]
                Then: tuist generate
                """
            }
            return XcodeGeneratorSetup(tool: .tuist, spec: tuist, regenerated: regenerated, inGit: inGit,
                                       specHasErgon: text.contains("ErgonMCP"), specEdits: edits)
        }
        return nil
    }

    /// The target names under `targets:` in an XcodeGen spec: keys indented one level below it.
    static func yamlTargets(_ text: String) -> [String] {
        var names: [String] = []
        var inTargets = false
        var indent: Int?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let spaces = line.prefix { $0 == " " }.count
            if spaces == 0 {
                inTargets = trimmed == "targets:"
                indent = nil
                continue
            }
            guard inTargets, trimmed.hasSuffix(":") || trimmed.contains(": ") else { continue }
            if indent == nil { indent = spaces }
            guard spaces == indent, let colon = trimmed.firstIndex(of: ":") else { continue }
            names.append(String(trimmed[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
        }
        return names
    }

    /// Whether `file` is in a git work tree, and whether git leaves it untracked there.
    static func gitTracking(_ file: String) -> (inGit: Bool, untracked: Bool) {
        let folder = (file as NSString).deletingLastPathComponent
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { return (false, false) }
        func git(_ arguments: [String]) -> Int32? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", folder] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            return process.terminationStatus
        }
        guard git(["rev-parse", "--is-inside-work-tree"]) == 0 else { return (false, false) }
        return (true, git(["ls-files", "--error-unmatch", file]) != 0)
    }
}
