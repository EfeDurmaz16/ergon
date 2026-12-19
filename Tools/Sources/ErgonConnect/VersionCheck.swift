import ErgonAdd
import Foundation

/// `ergon version --check`: does this CLI match the Ergon package the app builds with?
/// The CLI writes code that calls the package, so the two have to agree on major and minor.
public enum VersionCheck {
    public enum Verdict: Equatable, Sendable {
        /// Same major and minor.
        case match
        /// The app's package is older than this CLI: generated code may call what it lacks.
        case packageOlder
        /// This CLI is older than the app's package.
        case cliOlder
        /// The package version could not be read.
        case unknown
    }

    static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".").prefix(3).map { Int($0.prefix { $0.isNumber }) }
        guard parts.count >= 2, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    public static func compare(cli: String, package: String?) -> Verdict {
        guard let package, let mine = numbers(cli), let theirs = numbers(package) else { return .unknown }
        let a = Array(mine.prefix(2)), b = Array(theirs.prefix(2))
        if a == b { return .match }
        return a.lexicographicallyPrecedes(b) ? .cliOlder : .packageOlder
    }

    /// The version a checkout of the package declares: `sdkVersion = "x.y.z"` in MCPServer.swift.
    public static func packageVersion(inSource text: String) -> String? {
        guard let range = text.range(of: #"sdkVersion\s*=\s*"([0-9][0-9A-Za-z.\-]*)""#, options: .regularExpression) else { return nil }
        return text[range].split(separator: "\"").dropFirst().first.map(String.init)
    }

    /// Where the sources of the package an app builds with are: the local checkout, or the copy
    /// SwiftPM or Xcode fetched into the project's build folder. Empty before the first build.
    public static func packageSources(root: String, dependency: ErgonManifest.Dependency) -> [String] {
        let file = "Sources/ErgonMCP/MCPServer.swift"
        if let path = dependency.path {
            return [(path.hasPrefix("/") ? path : root + "/" + path) + "/" + file]
        }
        let name = dependency.url.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "ergon"
        return [".build/checkouts", ".build/xcode/SourcePackages/checkouts"].map { "\(root)/\($0)/\(name)/\(file)" }
    }

    /// The one command that brings the two back together, or nil when nothing is to do.
    public static func fix(_ verdict: Verdict, cli: String, dependency: ErgonManifest.Dependency, swiftpm: Bool) -> String? {
        switch verdict {
        case .match: return nil
        case .unknown: return swiftpm ? "swift build" : "ergon build"
        case .cliOlder: return "Update ergon: brew upgrade ergon, or pull the checkout and run ./scripts/install.sh"
        case .packageOlder:
            if dependency.path != nil { return "Pull the Ergon checkout at \(dependency.path ?? ""), then rebuild the app." }
            if dependency.branch != nil { return swiftpm ? "swift package update ergon" : "In Xcode: File, Packages, Update to Latest Package Versions." }
            return "ergon upgrade --ergon-url \(dependency.url ?? "<url>") --ergon-from \(cli)"
        }
    }
}
