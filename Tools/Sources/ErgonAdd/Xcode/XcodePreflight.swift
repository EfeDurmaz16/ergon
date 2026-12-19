import ErgonScan
import Foundation
import PathKit
import XcodeProj

/// Something in a project that makes `ergon build` fail on a machine that is not its author's,
/// found before the build: a tool a script phase runs that is not installed, CocoaPods or
/// Carthage dependencies that were never fetched, a binary framework that is not there, a git
/// submodule that is not checked out.
public struct XcodePreflightProblem: Equatable, Sendable {
    public enum Kind: String, Sendable { case scriptTool, cocoaPods, carthage, binaryFramework, submodule }
    public var kind: Kind
    /// What is wrong, in one sentence.
    public var problem: String
    /// The way through: a command to run, or `ergon build --stub <tool>`.
    public var fix: String
    /// For a script tool: the tool's name, which `--stub` takes.
    public var tool: String?
}

/// Script phases that only check the code (lint, format) can run with a stand-in that exits 0.
/// Generators (SwiftGen, Sourcery, R.swift) write code the build needs, so they must be installed.
let checkOnlyTools: Set<String> = ["swiftlint", "swiftformat", "periphery"]
let generatorTools: Set<String> = ["swiftgen", "sourcery", "rswift", "mockolo", "needle", "xcodegen", "tuist"]

extension XcodeProjectEditor {
    /// Each shell script phase of every native target: target name, phase name, script.
    static func scriptPhases(_ text: String) throws -> [(target: String, phase: String, script: String)] {
        let project = try parse(text)
        guard let root = try project.rootProject() else { return [] }
        return root.targets.flatMap { target in
            target.buildPhases.compactMap { $0 as? PBXShellScriptBuildPhase }.map {
                (target.name, $0.name ?? "Run Script", $0.shellScript ?? "")
            }
        }
    }

    /// Framework references that live in the repository (not built, not from a package), relative
    /// to the project folder: `Vendor/Foo.xcframework`, `Carthage/Build/Bar.xcframework`.
    static func binaryFrameworkPaths(_ text: String, projectFolder: String) throws -> [String] {
        let project = try parse(text)
        let sourceRoot = Path(projectFolder)
        return project.fileReferences.compactMap { reference in
            guard let path = reference.path, path.hasSuffix(".xcframework") || path.hasSuffix(".framework"),
                  reference.sourceTree == .group || reference.sourceTree == .sourceRoot || reference.sourceTree == .absolute else { return nil }
            // A reference outside every group has no full path; its path is then from the project folder.
            guard let full = (try? reference.fullPath(sourceRoot: sourceRoot)) ?? nil else { return path }
            return relative(full.string, to: projectFolder)
        }
    }
}

extension Workspace {
    /// What will stop the build of `manifest`'s project on this Mac, found without building.
    /// `stubs` are tools `--stub` stands in for, so they are not reported.
    public func xcodePreflight(_ manifest: ErgonManifest, stubs: Set<String> = [], path: String? = nil) -> [XcodePreflightProblem] {
        guard let project = manifest.target.project, let text = read(project + "/project.pbxproj") else { return [] }
        let folder = xcodeProjectFolder(project)
        let manager = FileManager.default
        var problems: [XcodePreflightProblem] = []
        // Xcode's script phases see the PATH xcodebuild starts with; Homebrew's and Mint's folders
        // count too, since most projects' scripts add them. A given `path` is taken as it is.
        let searchPath = path ?? ((ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin:" + NSHomeDirectory() + "/.mint/bin")

        // CocoaPods: the Podfile is there, the Pods are not, or not the ones the Podfile.lock names.
        let podfile = folder + "/Podfile"
        if manager.fileExists(atPath: podfile) {
            let lock = try? String(contentsOfFile: folder + "/Podfile.lock", encoding: .utf8)
            let manifestLock = try? String(contentsOfFile: folder + "/Pods/Manifest.lock", encoding: .utf8)
            if manifestLock == nil {
                problems.append(.init(kind: .cocoaPods, problem: "The project uses CocoaPods (Podfile), and the Pods folder is not installed.",
                                      fix: "cd \(ReportRenderer.shellQuoted(folder)) && pod install"))
            } else if let lock, lock != manifestLock {
                problems.append(.init(kind: .cocoaPods, problem: "Pods/Manifest.lock does not match Podfile.lock: the installed Pods are not the ones the project names.",
                                      fix: "cd \(ReportRenderer.shellQuoted(folder)) && pod install"))
            }
        }

        // Carthage: a Cartfile, and frameworks the project links from Carthage/Build that are not built.
        let frameworks = (try? XcodeProjectEditor.binaryFrameworkPaths(text, projectFolder: folder)) ?? []
        let missing = frameworks.filter { !manager.fileExists(atPath: folder + "/" + $0) }
        let carthage = missing.filter { $0.hasPrefix("Carthage/") }
        if manager.fileExists(atPath: folder + "/Cartfile"), !carthage.isEmpty || !manager.fileExists(atPath: folder + "/Carthage/Build") {
            problems.append(.init(kind: .carthage, problem: "The project uses Carthage (Cartfile), and \(carthage.isEmpty ? "Carthage/Build is not there" : carthage.joined(separator: ", ") + " \(carthage.count == 1 ? "is" : "are") not built").",
                                  fix: "cd \(ReportRenderer.shellQuoted(folder)) && carthage bootstrap --platform macOS --use-xcframeworks"))
        }

        // Git submodules: a path in .gitmodules that is an empty folder, or not there.
        var submodules: [String] = []
        if let modules = try? String(contentsOfFile: root + "/.gitmodules", encoding: .utf8) {
            for line in modules.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("path"), let equals = trimmed.firstIndex(of: "=") else { continue }
                let path = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                if ((try? manager.contentsOfDirectory(atPath: root + "/" + path)) ?? []).isEmpty { submodules.append(path) }
            }
        }
        if !submodules.isEmpty {
            problems.append(.init(kind: .submodule, problem: "The git submodule\(submodules.count == 1 ? "" : "s") \(submodules.joined(separator: ", ")) \(submodules.count == 1 ? "is" : "are") not checked out.",
                                  fix: "git -C \(ReportRenderer.shellQuoted(root)) submodule update --init --recursive"))
        }

        // Other binary frameworks the project links that are not in the tree.
        let inSubmodule = { (file: String) in submodules.contains { relative(folder + "/" + file, to: root).hasPrefix($0 + "/") } }
        for file in missing where !file.hasPrefix("Carthage/") && !inSubmodule(file) {
            problems.append(.init(kind: .binaryFramework, problem: "The project links \(file), which is not in the folder: a binary framework fetched by a script or a download its README names.",
                                  fix: "Fetch \((file as NSString).lastPathComponent) the way the project's README says, into \(relative(folder + "/" + file, to: root))."))
        }

        // Script phases that run a tool this Mac does not have.
        var seen: Set<String> = []
        for phase in (try? XcodeProjectEditor.scriptPhases(text)) ?? [] {
            for tool in checkOnlyTools.union(generatorTools).sorted() where !stubs.contains(tool) && !seen.contains(tool) {
                guard Self.runs(tool, in: phase.script), !Self.installed(tool, path: searchPath) else { continue }
                // A phase that already skips a missing tool (`if which swiftlint`) does not fail.
                if Self.guards(tool, in: phase.script) { continue }
                seen.insert(tool)
                if checkOnlyTools.contains(tool) {
                    problems.append(.init(kind: .scriptTool, problem: "The \"\(phase.phase)\" phase of \(phase.target) runs \(tool), which is not installed.",
                                          fix: "brew install \(tool), or skip it for Ergon builds only: ergon build --stub \(tool)", tool: tool))
                } else {
                    problems.append(.init(kind: .scriptTool, problem: "The \"\(phase.phase)\" phase of \(phase.target) runs \(tool), which is not installed. It writes code the build needs, so it cannot be skipped.",
                                          fix: "brew install \(tool)", tool: tool))
                }
            }
        }
        return problems
    }

    /// Whether `script` calls `tool` as a command (not as part of a longer word).
    static func runs(_ tool: String, in script: String) -> Bool {
        script.range(of: "(^|[\\s/\"'`;(|&])\(tool)([\\s\"'`;)|&]|$)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether `script` checks for `tool` before it runs it: `which`, `command -v`, `type`, `-x`.
    static func guards(_ tool: String, in script: String) -> Bool {
        script.range(of: "(which|command -v|type|hash)\\s+\(tool)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether `tool` is in one of the folders of `path`.
    static func installed(_ tool: String, path: String) -> Bool {
        path.split(separator: ":").map(String.init).contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + tool) }
    }

    /// A folder with a stand-in for each check-only tool in `tools`: a script that says it stood
    /// in and exits 0. `ergon build --stub` puts it first on PATH for that build only.
    public func xcodeStubFolder(_ tools: [String]) throws -> String {
        let refused = tools.filter { !checkOnlyTools.contains($0) }
        guard refused.isEmpty else {
            throw AddError("--stub stands in only for tools that check code (\(checkOnlyTools.sorted().joined(separator: ", "))). \(refused.joined(separator: ", ")) write\(refused.count == 1 ? "s" : "") code the build needs; install \(refused.count == 1 ? "it" : "them").")
        }
        // A new folder for each run, removed when the command ends: a stand-in from an earlier
        // --stub never comes first on PATH for a later build that did not ask for it.
        let folder = try TemporaryFolders.make("ergon-stubs")
        for tool in tools {
            let file = folder + "/" + tool
            try "#!/bin/sh\necho \"note: ergon build --stub \(tool): \(tool) did not run\" >&2\nexit 0\n".write(toFile: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        }
        return folder
    }
}

extension Workspace {
    /// What a failed build's log says went wrong, in words, with the way through. Empty when the
    /// log shows none of the failures ergon knows; the log itself is then the place to look.
    public func xcodeBuildFailureNotes(log: String) -> [String] {
        var notes: [String] = []
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if log.contains("Validate plug-in") || log.contains("must be enabled before it can be used") && log.contains("plug-in") {
            notes.append("xcodebuild stopped at \"Validate plug-in\": a package plugin is not trusted on this Mac. If you trust it, trust it in Xcode once, or run ergon build --trust-plugins, which adds -skipPackagePluginValidation to that build only.")
        }
        if log.contains("Validate macro") || log.contains("must be enabled before it can be used") && log.contains("macro") {
            notes.append("xcodebuild stopped at \"Validate macro\": a Swift macro is not trusted on this Mac. If you trust it, trust it in Xcode once, or run ergon build --trust-macros, which adds -skipMacroValidation to that build only.")
        }
        // A failed script phase: "PhaseScriptExecution <name with escaped spaces> <script path> ..."
        // followed later by "Command PhaseScriptExecution failed with a nonzero exit code".
        if log.contains("Command PhaseScriptExecution failed") {
            var phases: [String] = []
            for (index, line) in lines.enumerated() where line.contains("Command PhaseScriptExecution failed") {
                // The last phase that started before the failure is the one that failed.
                if let start = lines[..<index].lastIndex(where: { $0.hasPrefix("PhaseScriptExecution ") }) {
                    let name = Self.phaseName(lines[start])
                    if !phases.contains(name) { phases.append(name) }
                }
            }
            let tools = checkOnlyTools.union(generatorTools).sorted().filter { log.contains("\($0): command not found") || log.contains("\($0): No such file") }
            var line = "The script phase\(phases.count == 1 ? "" : "s") \(phases.isEmpty ? "of the project" : phases.map { "\"\($0)\"" }.joined(separator: ", ")) failed."
            if !tools.isEmpty {
                line += " It runs \(tools.joined(separator: ", ")), which is not installed."
                let stubbable = tools.filter { checkOnlyTools.contains($0) }
                if !stubbable.isEmpty { line += " Install it, or skip it for Ergon builds only: ergon build --stub \(stubbable.joined(separator: ","))." }
                else { line += " It writes code the build needs: install it." }
            } else {
                line += " Its output is just above that line in the log. A script that works on its author's Mac can need a tool, a file or an environment variable that is not here."
            }
            if log.contains("Sandbox:") && log.contains("deny") {
                line += " Xcode's script sandbox refused a file (ENABLE_USER_SCRIPT_SANDBOXING); under /tmp this happens because /tmp is a link to /private/tmp. Build from a folder that is not under /tmp."
            }
            notes.append(line)
        }
        let modules = Set(lines.compactMap { line -> String? in
            guard let range = line.range(of: "error: no such module '") else { return nil }
            return line[range.upperBound...].split(separator: "'").first.map(String.init)
        }).sorted()
        if !modules.isEmpty {
            notes.append("The build cannot find the module\(modules.count == 1 ? "" : "s") \(modules.joined(separator: ", ")): a dependency that was never fetched (pod install, carthage bootstrap, git submodule update --init) or a package that did not resolve.")
        }
        return notes
    }

    /// The phase name in a `PhaseScriptExecution` line, whose spaces Xcode escapes with `\`.
    static func phaseName(_ line: String) -> String {
        var name = ""
        var escaped = false
        for character in line.dropFirst("PhaseScriptExecution ".count) {
            if escaped { name.append(character); escaped = false }
            else if character == "\\" { escaped = true }
            else if character == " " { break }
            else { name.append(character) }
        }
        return name
    }
}

extension Workspace {
    /// The build's arguments pointed at `copy` (the project without Ergon's changes) and at
    /// `output` for its build folder. Each argument is rewritten on its own, as the text it is, so a
    /// root with a quote or a space in it is still found; nothing goes through a shell.
    public static func baselineArguments(_ arguments: [String], buildFolder: String, root: String, copy: String, output: String) -> [String] {
        arguments.map { argument in
            argument.replacingOccurrences(of: buildFolder, with: output).replacingOccurrences(of: root + "/", with: copy + "/")
        }
    }
}
