import ErgonVerify
import Foundation
import Testing
@testable import ErgonConnect

/// Runs a program and returns its status and standard output.
private func capture(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin"].merging(environment) { $1 }
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// A scratch folder with a space and a quote in its path.
private struct Scratch {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ergon bundle '\(UUID().uuidString)'", directoryHint: .isDirectory)

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    /// A stand-in program that prints its own name and arguments.
    func script(_ path: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"ran $(/usr/bin/basename \"$0\") $*\"\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    /// Writes the bundle and unpacks it the way an installer would.
    func install(_ spec: BundleSpec) throws -> URL {
        let file = root.appending(path: "\(spec.name).mcpb")
        try spec.archive().write(to: file)
        #expect(try capture("/usr/bin/unzip", ["-tq", file.path(percentEncoded: false)]).status == 0)
        let folder = root.appending(path: "installed-\(UUID().uuidString)", directoryHint: .isDirectory)
        #expect(try capture("/usr/bin/unzip", ["-q", file.path(percentEncoded: false), "-d", folder.path(percentEncoded: false)]).status == 0)
        return folder
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func spec(_ launch: BundleSpec.Launch, name: String = "timesheet") -> BundleSpec {
    BundleSpec(name: name, displayName: "Timesheet", version: "1.2.0", description: "Timesheet actions for AI clients.",
               author: "Example Dev",
               tools: [.init(name: "hoursLogged", description: "Hours logged on a project."), .init(name: "logWork", description: "Log \"work\".")],
               launch: launch)
}

@Suite("MCPB bundle")
struct BundleTests {
    /// The keys `mcpb-manifest-latest.schema.json` (manifest 0.3) allows. Both objects reject
    /// unknown keys, so a key outside these sets makes the bundle invalid.
    static let topLevel: Set<String> = [
        "$schema", "dxt_version", "manifest_version", "name", "display_name", "version", "description", "long_description",
        "author", "repository", "homepage", "documentation", "support", "icon", "icons", "screenshots", "localization",
        "server", "tools", "tools_generated", "prompts", "prompts_generated", "keywords", "license", "privacy_policies",
        "compatibility", "user_config", "_meta",
    ]

    @Test func manifestHasWhatTheSchemaRequiresAndNothingItRejects() throws {
        let manifest = try spec(.app(path: "/Applications/Timesheet.app", executable: "Timesheet", bundleIdentifier: "com.example.Timesheet")).manifest()
        let object = try #require(manifest.objectValue)
        #expect(Set(object.keys).isSubset(of: Self.topLevel))
        for required in ["manifest_version", "name", "version", "description", "author", "server"] { #expect(object[required] != nil) }
        #expect(manifest["manifest_version"] == "0.3")
        #expect(manifest["author"] == ["name": "Example Dev"])
        let server = try #require(manifest["server"]?.objectValue)
        #expect(Set(server.keys) == ["type", "entry_point", "mcp_config"])
        #expect(server["type"] == "binary")
        #expect(server["entry_point"] == "server/launch.sh")
        #expect(server["mcp_config"] == ["command": "/bin/sh", "args": ["${__dirname}/server/launch.sh"]])
        #expect(manifest["compatibility"] == ["platforms": ["darwin"]])
        #expect(manifest["tools"] == [
            ["name": "hoursLogged", "description": "Hours logged on a project."], ["name": "logWork", "description": "Log \"work\"."],
        ])
        #expect(object["tools_generated"] == nil)

        // The catalog's tools depend on what the user allowed, so none are listed.
        let catalog = try spec(.catalog(ergon: nil), name: "ergon").manifest()
        #expect(catalog["tools_generated"] == true)
        #expect(catalog["tools"] == nil)
    }

    @Test func refusesNamesAndVersionsTheFormatDoesNotAllow() {
        var bad = spec(.catalog(ergon: nil), name: "Time Sheet")
        #expect(throws: ConnectError.self) { try bad.manifest() }
        bad = spec(.catalog(ergon: nil))
        bad.version = "2.8"
        #expect(throws: ConnectError.self) { try bad.archive() }
        bad.version = "2.8.0-beta.1+5"
        #expect(throws: Never.self) { try bad.manifest() }
        bad.author = ""
        #expect(throws: ConnectError.self) { try bad.manifest() }
    }

    @Test func theSameInputGivesTheSameBytes() throws {
        let one = spec(.app(path: "/Applications/Timesheet.app", executable: "Timesheet", bundleIdentifier: nil))
        #expect(try one.archive() == (try one.archive()))
        #expect(try one.archive().prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
    }

    @Test func anInstalledAppBundleStartsTheAppsOwnMCP() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let binary = try scratch.script("My Apps/Time's Sheet.app/Contents/MacOS/Time Sheet")
        let app = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleExecutable": "Time Sheet", "CFBundleIdentifier": "com.example.timesheet", "CFBundleName": "Time Sheet",
            "CFBundleShortVersionString": "2.8",
        ], format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        let info = try AppBundleInfo(path: app.path(percentEncoded: false) + "/")
        #expect(info.executable == "Time Sheet")
        #expect(info.bundleIdentifier == "com.example.timesheet")
        #expect(info.version == "2.8")
        #expect(info.binary == binary.path(percentEncoded: false))

        let folder = try scratch.install(spec(.app(path: info.path, executable: info.executable, bundleIdentifier: nil)))
        let manifest = try JSON.parse(Data(contentsOf: folder.appending(path: "manifest.json")))
        #expect(manifest["name"] == "timesheet")
        // The client replaces ${__dirname} and runs command with args.
        let launcher = folder.appending(path: "server/launch.sh").path(percentEncoded: false)
        let result = try capture("/bin/sh", [launcher])
        #expect(result.status == 0)
        #expect(result.output == "ran Time Sheet mcp\n")

        // When the app is gone the launcher says so and fails, it does not hang.
        try FileManager.default.removeItem(at: app)
        let missing = try capture("/bin/sh", [launcher], environment: ["HOME": scratch.root.path(percentEncoded: false)])
        #expect(missing.status == 127)
        #expect(missing.output.contains("Timesheet was not found"))
        #expect(throws: ConnectError.self) { try AppBundleInfo(path: app.path(percentEncoded: false)) }
    }

    @Test func anEmbeddedExecutableKeepsItsModeAndRuns() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let binary = try scratch.script("build/Time Sheet")
        let folder = try scratch.install(spec(.embedded(binary: binary)))
        let copy = folder.appending(path: "server/Time Sheet").path(percentEncoded: false)
        #expect(FileManager.default.isExecutableFile(atPath: copy))
        #expect(try Data(contentsOf: URL(filePath: copy)) == (try Data(contentsOf: binary)))
        let launcher = folder.appending(path: "server/launch.sh").path(percentEncoded: false)
        #expect(try capture("/bin/sh", [launcher]).output == "ran Time Sheet mcp\n")
        // An installer that drops the executable bit still gets a working server.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy)
        #expect(try capture("/bin/sh", [launcher]).output == "ran Time Sheet mcp\n")
    }

    @Test func theCatalogBundleStartsErgonCatalogMCP() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let ergon = try scratch.script("bin dir/ergon")
        let folder = try scratch.install(spec(.catalog(ergon: ergon.path(percentEncoded: false)), name: "ergon"))
        let launcher = folder.appending(path: "server/launch.sh").path(percentEncoded: false)
        #expect(try capture("/bin/sh", [launcher]).output == "ran ergon catalog mcp\n")
    }

    @Test func largeFilesAreCompressedAndStillUnpackExactly() throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        var bytes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        bytes.append(Data((0..<4096).map { _ in UInt8.random(in: 0...255) }))
        let binary = scratch.root.appending(path: "Big")
        try bytes.write(to: binary)
        let bundle = spec(.embedded(binary: binary))
        #expect(try bundle.archive().count < bytes.count / 2)
        let folder = try scratch.install(bundle)
        #expect(try Data(contentsOf: folder.appending(path: "server/Big")) == bytes)
    }
}
