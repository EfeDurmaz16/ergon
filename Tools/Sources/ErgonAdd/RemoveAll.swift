import ErgonVerify
import Foundation

/// Everything `ergon remove --all` would change, worked out without writing.
public struct RemovalPlan: Sendable {
    public var manifest: ErgonManifest
    /// The last change deletes ergon.json.
    public var changes: [FileChange]
    /// Package.swift goes back to the bytes it had before the first `ergon add`: adding the
    /// dependency to the result gives the current file. false when its ergon lines were edited since.
    public var packageRestored: Bool
    /// What ergon leaves for the developer, one line each.
    public var leftovers: [String]
}

extension Workspace {
    /// Takes away the empty `xcshareddata/swiftpm/configuration` folders xcodebuild makes in the
    /// project's (and its workspace's) shared data once the project has a package, which Ergon's
    /// was. Only empty folders go, deepest first; anything with a file in it stays. Returns what
    /// was removed, relative to the root.
    @discardableResult
    public func removeEmptyPackageFolders(_ manifest: ErgonManifest) -> [String] {
        guard let project = manifest.target.project else { return [] }
        var containers = [project + "/project.xcworkspace"]
        if let workspace = xcodeWorkspace(project: project) { containers.append(workspace) }
        var removed: [String] = []
        let manager = FileManager.default
        for container in containers {
            for folder in ["xcshareddata/swiftpm/configuration", "xcshareddata/swiftpm", "xcshareddata"] {
                let path = container + "/" + folder
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: root + "/" + path, isDirectory: &isDirectory), isDirectory.boolValue,
                      (try? manager.contentsOfDirectory(atPath: root + "/" + path))?.isEmpty == true else { break }
                guard (try? manager.removeItem(atPath: root + "/" + path)) != nil else { break }
                removed.append(path)
            }
        }
        return removed
    }

    /// Takes every tool, the generated files, the entry point edit, the package dependency and
    /// ergon.json out of the project. Pure: reads files, writes none.
    public func planRemoveAll(force: Bool = false) throws -> RemovalPlan {
        guard var manifest = try loadManifest() else { throw AddError("No ergon.json in \(root). There is nothing of ergon to remove.") }
        manifest.actions = []
        var changes = try plan(manifest, force: force).filter { $0.path != ErgonManifest.fileName }
        var restored = true
        if manifest.target.kind == .swiftpm, let name = manifest.target.name, let text = read("Package.swift") {
            let removed = removeErgonDependency(text, targetName: name, dependency: manifest.ergon, root: root, commas: manifest.target.addedCommas)
            if removed.text != text {
                changes.append(FileChange(path: "Package.swift", old: text, new: removed.text,
                                          note: "Takes the ergon package and the ErgonMCP product back out of \(name)."))
            }
            restored = removed.exact
        }
        changes.append(FileChange(path: ErgonManifest.fileName, old: read(ErgonManifest.fileName), new: nil, note: nil))

        var leftovers: [String] = []
        leftovers += ergonPinNotes(manifest)
        // Hooks, checks and marker comments are the developer's own code.
        let folder = root + "/" + manifest.target.path
        // A link can still lead out: only a folder whose real path is inside the project is read.
        guard Self.isInside(folder, root: root) else {
            throw AddError("ergon.json's target path \(manifest.target.path) leads outside \(root), so remove --all does not read it.")
        }
        let generated = [Self.actionsFile, Self.entryFile]
        let files = (FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String } ?? [])
            .filter { $0.hasSuffix(".swift") && !generated.contains(($0 as NSString).lastPathComponent) }.sorted()
        var importing: [String] = []
        var marked: [String] = []
        for file in files {
            guard let text = read(manifest.target.path + "/" + file) else { continue }
            if text.contains("import ErgonMCP") || text.contains("import ErgonCore") { importing.append(file) }
            if text.contains("@ErgonAction(") { marked.append(file) }
        }
        if !importing.isEmpty {
            leftovers.append("Your own code still imports Ergon and will not build without it: " + importing.joined(separator: ", "))
        }
        if !marked.isEmpty {
            leftovers.append("`// @ErgonAction` comments are yours and stay (they are only comments): " + marked.joined(separator: ", "))
        }
        return RemovalPlan(manifest: manifest, changes: changes, packageRestored: restored, leftovers: leftovers)
    }
}

extension Workspace {
    /// `path` exists and its real path is `root`'s real path or inside it. A path that does not
    /// exist yet is judged by its nearest existing parent.
    static func isInside(_ path: String, root: String) -> Bool {
        func real(_ path: String) -> String? {
            var current = path
            while !current.isEmpty, current != "/" {
                if let resolved = realpath(current, nil) {
                    defer { free(resolved) }
                    let rest = String(path.dropFirst(current.count))
                    return String(cString: resolved) + rest
                }
                current = (current as NSString).deletingLastPathComponent
            }
            return nil
        }
        // Not standardizingPath: it drops /private from /private/var, which realpath gives.
        guard let inner = real(path), let outer = real(root), !inner.split(separator: "/").contains("..") else { return false }
        return inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }
}

extension Workspace {
    /// One line for each Package.resolved that still pins the ergon package after it was taken
    /// out, with the one step that clears it. ergon does not rewrite the file: it pins the
    /// project's other packages too. Empty when no file pins ergon (a local ergon is never pinned).
    public func ergonPinNotes(_ manifest: ErgonManifest) -> [String] {
        var files: [(path: String, fix: String)] = []
        if manifest.target.kind == .swiftpm {
            files.append(("Package.resolved", "`swift package resolve` rewrites it"))
        } else if let project = manifest.target.project {
            let resolve = "in Xcode, File > Packages > Resolve Package Versions, or run xcodebuild -resolvePackageDependencies"
            if let workspace = xcodeWorkspace(project: project) {
                files.append((workspace + "/xcshareddata/swiftpm/Package.resolved", resolve + " -workspace " + ShellWord.quoted(root + "/" + workspace) + " -scheme <scheme>"))
            }
            files.append((project + "/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", resolve + " -project " + ShellWord.quoted(root + "/" + project)))
        }
        return files.compactMap { file in
            guard let text = read(file.path), Self.pinsErgon(text) else { return nil }
            return "\(file.path) still pins ergon. To clear it, \(file.fix)."
        }
    }

    /// The Package.resolved text pins a package named ergon (versions 1 to 3 of the format).
    static func pinsErgon(_ text: String) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        let pins = (json["pins"] as? [[String: Any]]) ?? ((json["object"] as? [String: Any])?["pins"] as? [[String: Any]]) ?? []
        return pins.contains { pin in
            let name = ((pin["identity"] ?? pin["package"]) as? String)?.lowercased()
            let location = ((pin["location"] ?? pin["repositoryURL"]) as? String)?.lowercased() ?? ""
            return name == "ergon" || location.hasSuffix("/ergon") || location.hasSuffix("/ergon.git")
        }
    }
}
