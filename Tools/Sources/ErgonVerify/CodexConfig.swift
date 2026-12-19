import Foundation

/// The name the server under test is registered as in the throwaway Codex config.
public let codexServerName = "ergon"

/// A TOML basic string. Quotes, backslashes and control characters are escaped, so any
/// path (spaces, quotes, unicode) round-trips exactly.
public func tomlString(_ value: String) -> String {
    var out = "\""
    for scalar in value.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
            if scalar.value < 0x20 || scalar.value == 0x7F {
                out += String(format: "\\u%04X", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }
    return out + "\""
}

/// A TOML inline array of basic strings.
public func tomlArray(_ values: [String]) -> String {
    "[" + values.map(tomlString).joined(separator: ", ") + "]"
}

/// The config.toml for an isolated Codex home: no model provider that can answer (it points
/// at 127.0.0.1:1), no update checks, analytics, shell, plugins, apps, hooks or browser, and
/// exactly one stdio MCP server, the one under test. Mirrors Connect/src/verify.ts.
///
/// `liveTemporary` is for a check against the running app: the server gets that folder as its
/// TMPDIR, where the app's socket is, and no ERGON_LOCAL, so `<App> mcp` relays to the app.
/// Codex itself keeps the isolated TMPDIR.
public func renderCodexConfig(command: [String], passing extra: [String] = [], liveTemporary: String? = nil) -> String {
    let own = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL"]
    let variables = own.filter { liveTemporary == nil || ($0 != "TMPDIR" && $0 != "ERGON_LOCAL") } + extra.sorted()
    // ERGON_SOCKET_DIR is what an app built with it reads; TMPDIR places an older build.
    let moved = ProcessInfo.processInfo.environment["ERGON_SOCKET_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    let live = liveTemporary.map {
        "env = { TMPDIR = \(tomlString($0))" + (moved.map { ", ERGON_SOCKET_DIR = \(tomlString($0))" } ?? "") + " }\n"
    } ?? ""
    precondition(!command.isEmpty, "command needs an executable")
    return """
        check_for_update_on_startup = false
        cli_auth_credentials_store = "file"
        mcp_oauth_credentials_store = "file"
        analytics.enabled = false
        chatgpt_base_url = "http://127.0.0.1:1"
        model_provider = "offline"
        model_providers.offline.name = "Offline"
        model_providers.offline.base_url = "http://127.0.0.1:1/v1"
        model_providers.offline.supports_websockets = false
        features.apps = false
        features.workspace_dependencies = false
        features.code_mode_host = false
        features.shell_tool = false
        features.browser_use = false
        features.computer_use = false
        features.api_key_model_discovery = false
        features.remote_plugin = false
        features.plugins = false
        features.hooks = false
        features.shell_snapshot = false
        features.skip_host_skill_discovery = true
        features.mcp_lazy_stdio_startup = false
        [mcp_servers.\(codexServerName)]
        command = \(tomlString(command[0]))
        args = \(tomlArray(Array(command.dropFirst())))
        env_vars = \(tomlArray(variables))
        \(live)
        """
}

/// A temporary home for one verification run. `codex` is the CODEX_HOME inside it.
struct IsolatedHome {
    let root: URL
    /// Set for a signed, sandboxed app, which may write only inside its container.
    var sandboxReceipts: URL?
    /// Variables the server under test gets on top of the isolated ones, such as the catalog
    /// folder for `ergon catalog mcp`. The caller names each one; nothing else passes through.
    var extra: [String: String] = [:]
    /// Set for a check against the running app: the folder its socket is under (the caller's
    /// own temporary folder). The server then relays to the app. The server's own home and receipt
    /// folder stay isolated; the running app writes its receipt for each call in its real log.
    var liveTemporary: String?
    var codex: URL { root.appending(path: "codex", directoryHint: .isDirectory) }

    /// `command` is the server command line. When its executable is a signed app that runs in
    /// the App Sandbox, the throwaway receipt folder goes in that app's container: anywhere else
    /// the app may not create it, and its server exits before it answers.
    static func create(command: [String] = []) throws -> IsolatedHome {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let id = UUID().uuidString
        let root = base.appending(path: "ergon-verify-\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var home = IsolatedHome(root: root)
        if let executable = command.first, let temporary = sandboxTemporary(for: executable) {
            home.sandboxReceipts = temporary.appending(path: "ergon-verify-\(id)", directoryHint: .isDirectory)
        }
        return home
    }

    /// `~/Library/Containers/<bundle id>/Data/tmp` when `executable` is the main executable of an
    /// app bundle whose signature turns on the App Sandbox, else nil.
    static func sandboxTemporary(
        for executable: String, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        guard let range = executable.range(of: ".app/Contents/MacOS/", options: .backwards) else { return nil }
        let app = String(executable[..<range.lowerBound]) + ".app"
        guard let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty, !bundleID.contains("/"),
              sandboxed(app) else { return nil }
        return home.appending(path: "Library/Containers/\(bundleID)/Data/tmp", directoryHint: .isDirectory)
    }

    /// Whether the code signature of `app` holds `com.apple.security.app-sandbox` set to true.
    static func sandboxed(_ app: String) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/codesign")
        process.arguments = ["-d", "--entitlements", "-", "--xml", app]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return plist["com.apple.security.app-sandbox"] as? Bool == true
    }

    func writeCodexConfig(command: [String]) throws {
        try FileManager.default.createDirectory(
            at: codex, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = codex.appending(path: "config.toml")
        guard
            FileManager.default.createFile(
                atPath: file.path(percentEncoded: false), contents: Data(renderCodexConfig(command: command, passing: Array(extra.keys), liveTemporary: liveTemporary).utf8),
                attributes: [.posixPermissions: 0o600])
        else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// The environment for `codex app-server`: nothing from the caller but PATH, and proxies
    /// that go nowhere, so no request can leave the machine.
    func codexEnvironment(path: String) -> [String: String] {
        let home = plain(root)
        return extra.merging([
            "HOME": home, "CODEX_HOME": plain(codex), "CFFIXED_USER_HOME": home,
            "TMPDIR": home, "GIT_CEILING_DIRECTORIES": plain(root.deletingLastPathComponent()),
            "PATH": path, "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1",
            "NO_PROXY": "127.0.0.1", "ERGON_RECEIPTS_DIR": plain(receipts), "ERGON_LOCAL": "1",
        ]) { $1 }
    }

    /// Where the server under test writes receipts. Without it an Ergon app would append to its
    /// real log in ~/Library/Application Support/<App>/Ergon.
    var receipts: URL { sandboxReceipts ?? root.appending(path: "receipts", directoryHint: .isDirectory) }

    /// The environment for a server launched directly.
    func serverEnvironment(path: String) -> [String: String] {
        let home = plain(root)
        // Foundation resolves ~/Library from CFFIXED_USER_HOME, not HOME.
        // ERGON_LOCAL: without a live check, never relay into the user's running app, even if the socket were reachable.
        var variables = ["HOME": home, "CFFIXED_USER_HOME": home, "TMPDIR": liveTemporary ?? home, "PATH": path,
                         "ERGON_RECEIPTS_DIR": plain(receipts)]
        if liveTemporary == nil { variables["ERGON_LOCAL"] = "1" }
        if liveTemporary != nil, let moved = ProcessInfo.processInfo.environment["ERGON_SOCKET_DIR"], !moved.isEmpty {
            variables["ERGON_SOCKET_DIR"] = moved
        }
        return extra.merging(variables) { $1 }
    }

    /// A filesystem path without a trailing slash.
    func plain(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    func remove() throws {
        if let sandboxReceipts, FileManager.default.fileExists(atPath: sandboxReceipts.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: sandboxReceipts)
        }
        try FileManager.default.removeItem(at: root)
    }
}
