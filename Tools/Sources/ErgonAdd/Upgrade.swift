import Foundation
import SwiftParser
import SwiftSyntax

// `ergon upgrade`: move an existing project to another source of the Ergon package (a local
// checkout, or the repository URL that CI and other machines can resolve), carry ergon.json to
// the version this CLI reads, and regenerate.

extension ErgonManifest.Dependency {
    /// A checkout on this Mac. `path` is written to Package.swift as given.
    public static func local(path: String) -> Self { Self(path: path, url: nil, from: nil, branch: nil) }

    /// The repository. A branch wins over a version; with neither, the version is 0.1.0.
    public static func remote(url: String, from: String? = nil, branch: String? = nil) -> Self {
        Self(path: nil, url: url, from: branch == nil ? from : nil, branch: branch)
    }

    /// The `.package(...)` line for Package.swift.
    var packageExpression: String? {
        if let path { return ".package(name: \(literal(Self.localName)), path: \(literal(path)))" }
        guard let url else { return nil }
        if let branch { return ".package(url: \(literal(url)), branch: \(literal(branch)))" }
        return ".package(url: \(literal(url)), from: \(literal(from ?? "0.1.0")))"
    }

    /// One line for a person: where the package comes from.
    public var summary: String {
        if let path { return "local checkout \(path)" }
        guard let url else { return "nothing" }
        return branch.map { "\(url), branch \($0)" } ?? "\(url), from \(from ?? "0.1.0")"
    }
}

private final class PackageCalls: SyntaxVisitor {
    var calls: [FunctionCallExprSyntax] = []
    init() { super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        calls.append(node)
        return .visitChildren
    }
}

private func called(_ call: FunctionCallExprSyntax) -> String {
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self) { return member.declName.baseName.text }
    return call.calledExpression.trimmedDescription
}

/// Replaces the ergon package line that names `old` with the line for `new`, and points every
/// `.product(name: "ErgonMCP", package: ...)` at the new package identity. Every other byte of
/// Package.swift stays. Text that already names `new` comes back unchanged.
func repointErgonDependency(_ text: String, from old: ErgonManifest.Dependency, to new: ErgonManifest.Dependency, root: String? = nil) throws -> String {
    guard let source = new.packageExpression else { throw AddError("The new Ergon dependency has no path or url.") }
    let finder = PackageCalls()
    finder.walk(Parser.parse(source: text))
    guard let package = finder.calls.first(where: { called($0) == "Package" }),
          let array = package.arguments.first(where: { $0.label?.text == "dependencies" })?.expression.as(ArrayExprSyntax.self)
    else { throw AddError("Package.swift has no `dependencies:` array to change. Put \(source) there by hand.") }

    var edits: [(start: Int, end: Int, replacement: String)] = []
    func replace(_ expression: ExprSyntax, with replacement: String) {
        guard expression.trimmedDescription != replacement else { return }
        edits.append((expression.positionAfterSkippingLeadingTrivia.utf8Offset, expression.endPositionBeforeTrailingTrivia.utf8Offset, replacement))
    }

    let packages = array.elements.filter { $0.expression.as(FunctionCallExprSyntax.self).map(called) == "package" }
    func names(_ dependency: ErgonManifest.Dependency) -> ArrayElementSyntax? {
        guard let key = dependency.path ?? dependency.url else { return nil }
        if let exact = packages.first(where: { $0.expression.trimmedDescription.contains(literal(key)) }) { return exact }
        // The same checkout under another spelling: `../ergon` in the file, an absolute path in ergon.json.
        guard let wanted = dependency.path, let root else { return nil }
        func folder(_ path: String) -> String {
            URL(fileURLWithPath: path.hasPrefix("/") ? path : root + "/" + path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        return packages.first { element in
            guard let call = element.expression.as(FunctionCallExprSyntax.self),
                  let written = call.arguments.first(where: { $0.label?.text == "path" })?.expression.as(StringLiteralExprSyntax.self)?
                      .segments.compactMap({ $0.as(StringSegmentSyntax.self)?.content.text }).joined() else { return false }
            return folder(written) == folder(wanted)
        }
    }
    // The line ergon.json describes, or, when someone already edited Package.swift by hand, the line for the new source.
    guard let line = names(old) ?? names(new) else {
        throw AddError("Package.swift has no .package line for the Ergon dependency in ergon.json (\(old.summary)). Replace the ergon package line with \(source) by hand, then run this again.")
    }
    replace(line.expression, with: source)

    let product = ".product(name: \"ErgonMCP\", package: \(literal(new.identity)))"
    for call in finder.calls where called(call) == "product" {
        let arguments = Array(call.arguments)
        guard arguments.first?.label?.text == "name", arguments.first?.expression.trimmedDescription == "\"ErgonMCP\"" else { continue }
        replace(ExprSyntax(call), with: product)
    }
    guard !edits.isEmpty else { return text }
    var bytes = Array(text.utf8)
    for edit in edits.sorted(by: { $0.start > $1.start }) {
        bytes.replaceSubrange(edit.start..<edit.end, with: Array(edit.replacement.utf8))
    }
    return String(decoding: bytes, as: UTF8.self)
}

/// A change to ergon.json's shape between two versions of the file format.
struct ManifestMigration: Sendable {
    /// The version this step reads. It writes `from + 1`.
    var from: Int
    var summary: String
    var apply: @Sendable (inout [String: Any]) throws -> Void
}

public struct UpgradePlan {
    public var manifest: ErgonManifest
    /// What was decided, one line each, in order.
    public var steps: [String]
    public var changes: [FileChange]
}

extension Workspace {
    /// Format changes, oldest first. Empty while version 1 is the only format.
    static let manifestMigrations: [ManifestMigration] = []

    /// Carries ergon.json text to the current format. Returns the text and what each step did.
    static func migrateManifest(_ text: String, migrations: [ManifestMigration] = manifestMigrations,
                                current: Int = ErgonManifest.currentVersion) throws -> (text: String, steps: [String]) {
        guard var object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw AddError("ergon.json is not a JSON object.")
        }
        guard var version = object["version"] as? Int else { throw AddError("ergon.json has no version number.") }
        if version > current {
            throw AddError("ergon.json has version \(version); this ergon reads version \(current). Update ergon itself first (brew upgrade ergon, or scripts/install.sh from a newer checkout).")
        }
        guard version < current else { return (text, []) }
        var steps: [String] = []
        while version < current {
            guard let step = migrations.first(where: { $0.from == version }) else {
                throw AddError("ergon.json has version \(version) and this ergon has no step from it to \(current).")
            }
            try step.apply(&object)
            version += 1
            object["version"] = version
            steps.append("ergon.json version \(version - 1) to \(version): \(step.summary)")
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (String(decoding: data, as: UTF8.self) + "\n", steps)
    }

    /// Plans an upgrade: the format of ergon.json, the Ergon dependency when `dependency` names a
    /// new one, and every generated file. Writes nothing; pass the changes to `apply`.
    public func upgrade(to dependency: ErgonManifest.Dependency? = nil, force: Bool = false) throws -> UpgradePlan {
        guard let text = read(ErgonManifest.fileName) else {
            throw AddError("No ergon.json in \(root). There is nothing to upgrade.")
        }
        let migrated = try Self.migrateManifest(text)
        var steps = migrated.steps
        var manifest = try ErgonManifest.decode(migrated.text)

        var packageText: String?
        var replacedPath: String?
        var dependency = dependency
        if manifest.target.kind == .xcode, let path = dependency?.path, !path.hasPrefix("/") {
            // The project file names the checkout relative to the project's folder, so a path
            // typed relative to the shell's folder is made absolute first, as `ergon add` does.
            dependency?.path = URL(fileURLWithPath: path).standardizedFileURL.path
        }
        if let dependency, dependency != manifest.ergon {
            switch manifest.target.kind {
            case .swiftpm:
                guard let current = read("Package.swift") else { throw AddError("No Package.swift in \(root).") }
                packageText = try repointErgonDependency(current, from: manifest.ergon, to: dependency, root: root)
            case .xcode:
                // The reference lives in the project file, which `plan` rewrites. An older
                // ergon.json that does not name the project gives it nothing to rewrite.
                guard manifest.target.project != nil, manifest.target.name != nil else {
                    throw AddError("ergon.json does not record this app's Xcode project and target, so the package reference "
                        + "cannot be moved for you. In Xcode, remove the Ergon package under Package Dependencies and add "
                        + "\(dependency.summary), with ErgonMCP on the app target. Then set \"ergon\" in ergon.json to match.")
                }
                replacedPath = manifest.ergon.path
            }
            steps.append("Ergon dependency: \(manifest.ergon.summary) becomes \(dependency.summary)")
            manifest.ergon = dependency
        }

        var changes = try plan(manifest, force: force, replacingErgonPath: replacedPath)
        if let packageText, let name = manifest.target.name {
            // `plan` read Package.swift from disk, where the old line still is. Its change is replaced.
            changes.removeAll { $0.path == "Package.swift" }
            let final = try addErgonDependency(packageText, targetName: name, dependency: manifest.ergon, root: root)
            let old = read("Package.swift")
            if old != final {
                let change = FileChange(path: "Package.swift", old: old, new: final, note: "The ergon package line now names \(manifest.ergon.summary).")
                changes.insert(change, at: changes.firstIndex { $0.path == ErgonManifest.fileName } ?? changes.count)
            }
        }
        return UpgradePlan(manifest: manifest, steps: steps, changes: changes)
    }
}
