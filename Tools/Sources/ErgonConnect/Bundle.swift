import ErgonVerify
import Foundation

/// An `.mcpb` bundle (MCP Bundle, manifest version 0.3): a ZIP with `manifest.json` and a
/// launcher. Claude Desktop installs one on double-click.
///
/// The bundle does not copy a Mac app. A copied app binary would run outside its `.app`, and
/// the user would end up with two versions. Instead the launcher finds the installed app (or
/// the `ergon` CLI for the catalog) and starts its `mcp`. `embedded` is for a plain executable
/// that has no `.app` around it.
public struct BundleSpec: Sendable, Equatable {
    public enum Launch: Sendable, Equatable {
        /// `ergon catalog mcp`, with the path of `ergon` at bundle time tried first.
        case catalog(ergon: String?)
        /// `<App>.app/Contents/MacOS/<executable> mcp`. The app is looked up where it was at
        /// bundle time, in the Applications folders, then by bundle identifier.
        case app(path: String, executable: String, bundleIdentifier: String?)
        /// A copy of the executable inside the bundle.
        case embedded(binary: URL)
    }

    public struct Tool: Sendable, Equatable {
        public var name: String
        public var description: String
        public init(name: String, description: String) {
            self.name = name
            self.description = description
        }
    }

    /// Machine name: lowercase letters, digits and dashes.
    public var name: String
    public var displayName: String
    public var version: String
    public var description: String
    public var author: String
    public var tools: [Tool]
    public var launch: Launch

    public init(name: String, displayName: String, version: String, description: String, author: String,
                tools: [Tool], launch: Launch) {
        self.name = name
        self.displayName = displayName
        self.version = version
        self.description = description
        self.author = author
        self.tools = tools
        self.launch = launch
    }

    public static let manifestVersion = "0.3"
    public static let launcherPath = "server/launch.sh"

    /// The manifest as the MCPB schema defines it. Only keys the schema knows are written:
    /// it rejects unknown ones.
    public func manifest() throws -> JSON {
        guard name.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil else {
            throw ConnectError("Bundle name \"\(name)\" must be lowercase letters, digits and dashes.")
        }
        guard version.range(of: #"^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$"#, options: .regularExpression) != nil else {
            throw ConnectError("Bundle version \"\(version)\" must be a semantic version such as 1.2.0. Pass --version.")
        }
        for (label, value) in [("description", description), ("author", author), ("display name", displayName)] where value.isEmpty {
            throw ConnectError("The bundle needs a \(label).")
        }
        var manifest: [String: JSON] = [
            "manifest_version": .string(Self.manifestVersion),
            "name": .string(name),
            "display_name": .string(displayName),
            "version": .string(version),
            "description": .string(description),
            "author": ["name": .string(author)],
            "server": [
                "type": "binary",
                "entry_point": .string(Self.launcherPath),
                // Run through /bin/sh so the bundle works even if an installer drops the
                // executable bit when it unpacks the archive.
                "mcp_config": ["command": "/bin/sh", "args": [.string("${__dirname}/" + Self.launcherPath)]],
            ],
            "compatibility": ["platforms": ["darwin"]],
        ]
        if case .catalog = launch {
            // The catalog's tools depend on which apps the user allowed.
            manifest["tools_generated"] = true
        } else {
            manifest["tools"] = .array(tools.map { ["name": .string($0.name), "description": .string($0.description)] })
        }
        return .object(manifest)
    }

    /// The shell script the client runs. It only looks for a program and replaces itself with it.
    public func launcher() -> String {
        var lines = ["#!/bin/sh", "# Written by `ergon bundle`. Starts the MCP server this bundle stands for."]
        switch launch {
        case .catalog(let ergon):
            let candidates = (ergon.map { [quote($0)] } ?? []) + ["/opt/homebrew/bin/ergon", "/usr/local/bin/ergon", "\"$HOME/.local/bin/ergon\""]
            lines += [
                "for candidate in \(candidates.joined(separator: " ")); do",
                "  if [ -x \"$candidate\" ]; then exec \"$candidate\" catalog mcp; fi",
                "done",
                "echo \"ergon was not found. Install it (https://github.com/EfeDurmaz16/ergon), then restart this client.\" >&2",
                "exit 127",
            ]
        case .app(let path, let executable, let bundleIdentifier):
            let appName = (path as NSString).lastPathComponent
            let inside = "/Contents/MacOS/" + executable
            lines += [
                "for app in \(quote(path)) \(quote("/Applications/" + appName)) \"$HOME\"/\(quote("Applications/" + appName)); do",
                "  if [ -x \"$app\"\(quote(inside)) ]; then exec \"$app\"\(quote(inside)) mcp; fi",
                "done",
            ]
            if let bundleIdentifier {
                lines += [
                    "app=$(/usr/bin/mdfind \(quote("kMDItemCFBundleIdentifier == \"\(bundleIdentifier)\"")) 2>/dev/null | /usr/bin/head -n 1)",
                    "if [ -n \"$app\" ] && [ -x \"$app\"\(quote(inside)) ]; then exec \"$app\"\(quote(inside)) mcp; fi",
                ]
            }
            lines += ["echo \(quote("\(displayName) was not found. Install it, then restart this client.")) >&2", "exit 127"]
        case .embedded(let binary):
            lines += [
                "binary=\"$(/usr/bin/dirname \"$0\")\"/\(quote(binary.lastPathComponent))",
                "[ -x \"$binary\" ] || /bin/chmod +x \"$binary\" 2>/dev/null",
                "exec \"$binary\" mcp",
            ]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The bytes of the `.mcpb` file.
    public func archive() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var files = [
            ZipArchive.File(path: "manifest.json", data: try encoder.encode(try manifest()) + Data("\n".utf8)),
            ZipArchive.File(path: Self.launcherPath, data: Data(launcher().utf8), mode: 0o755),
        ]
        if case .embedded(let binary) = launch {
            guard let data = FileManager.default.contents(atPath: binary.path(percentEncoded: false)) else {
                throw ConnectError("Cannot read \(binary.path(percentEncoded: false)).")
            }
            files.append(ZipArchive.File(path: "server/" + binary.lastPathComponent, data: data, mode: 0o755))
        }
        return try ZipArchive(files: files).data()
    }

    /// A single-quoted shell word.
    func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// What `Info.plist` of a `.app` says about it.
public struct AppBundleInfo: Sendable, Equatable {
    public var path: String
    public var executable: String
    public var bundleIdentifier: String?
    public var name: String
    public var version: String?

    /// Throws when `path` is not an app bundle with a readable Info.plist and executable.
    public init(path: String) throws {
        let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        let plistPath = url.appending(path: "Contents/Info.plist").path(percentEncoded: false)
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw ConnectError("\(path) is not an app bundle: no readable Contents/Info.plist.") }
        guard let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty else {
            throw ConnectError("\(plistPath) has no CFBundleExecutable.")
        }
        var clean = url.path(percentEncoded: false)
        while clean.count > 1, clean.hasSuffix("/") { clean.removeLast() }
        self.path = clean
        self.executable = executable
        bundleIdentifier = plist["CFBundleIdentifier"] as? String
        name = plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String
            ?? ((clean as NSString).lastPathComponent as NSString).deletingPathExtension
        version = plist["CFBundleShortVersionString"] as? String
    }

    public var binary: String { path + "/Contents/MacOS/" + executable }
}
