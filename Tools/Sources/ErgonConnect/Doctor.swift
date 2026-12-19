import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

/// One line of `ergon doctor`. `id` is a stable name for the state, so a script, an issue
/// report or a support answer can refer to it.
public struct Finding: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case ok
        /// Works, but something the developer probably wants is not set up.
        case warning
        /// A tool call would fail.
        case failure
        /// Not checked, with the reason in `detail`.
        case skipped
    }

    public var id: String
    public var status: Status
    /// What was checked, a few words.
    public var subject: String
    public var detail: String
    /// One command or one sentence that resolves it.
    public var fix: String?

    public init(_ id: String, _ status: Status, _ subject: String, _ detail: String, fix: String? = nil) {
        self.id = id
        self.status = status
        self.subject = subject
        self.detail = detail
        self.fix = fix
    }
}

/// What a child process did. nil from the runner means it could not start or timed out.
public struct ProcessOutput: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct DoctorInputs: Sendable {
    /// The app's project folder.
    public var project: String
    public var environment: ClientEnvironment
    /// The path of the running `ergon`, which a catalog entry points at.
    public var ergon: String
    public var ergonVersion: String
    /// The built app executable, when the caller knows it (`--binary`).
    public var binary: String?
    public var catalog: URL
    /// Where apps put their live socket folder: the process temporary directory.
    public var temporaryDirectory: String
    public var userID: UInt32
    /// The account's own home folder, where macOS keeps sandbox containers. It is not $HOME:
    /// a shell that sets HOME elsewhere does not move the containers. nil means the same as HOME.
    public var accountHome: String?
    /// Runs a program with a hard timeout. Injected so tests never start real tools.
    public var run: @Sendable (_ executable: String, _ arguments: [String], _ environment: [String: String]) -> ProcessOutput?
    /// Whether this Mac can ask for Touch ID or the account password. nil means it was not asked.
    public var deviceOwnerAvailable: (@Sendable () -> Bool)?
    /// Whether something accepts a connection on a socket path. A file alone does not count.
    public var socketAccepts: @Sendable (String) -> Bool = AppLauncher.socketAccepts
    /// The executable of the process that listens on a socket path, when it can be read.
    public var socketOwner: @Sendable (String) -> String? = SocketOwner.executable

    public init(project: String, environment: ClientEnvironment, ergon: String, ergonVersion: String, binary: String? = nil,
                catalog: URL, temporaryDirectory: String, userID: UInt32,
                run: @escaping @Sendable (String, [String], [String: String]) -> ProcessOutput?,
                deviceOwnerAvailable: (@Sendable () -> Bool)? = nil) {
        self.project = project
        self.environment = environment
        self.ergon = ergon
        self.ergonVersion = ergonVersion
        self.binary = binary
        self.catalog = catalog
        self.temporaryDirectory = temporaryDirectory
        self.userID = userID
        self.run = run
        self.deviceOwnerAvailable = deviceOwnerAvailable
    }
}

/// The checks behind `ergon doctor`, in the order a first call depends on them. Nothing here
/// writes anywhere or changes a client.
public enum Doctor {
    /// Every state `ergon doctor` can name, for the documentation and its test.
    public static let knownIDs = [
        "swift_missing", "ergon_in_build_folder", "no_project", "no_manifest", "manifest_invalid",
        "read_with_effect", "generated_stale", "generated_refused", "app_binary_unknown", "app_not_built", "mcp_check_timeout",
        "hook_missing", "mcp_check_failed", "tools_mismatch", "socket_folder_unsafe", "app_not_running",
        "client_not_installed", "client_config_invalid", "client_entry_missing", "client_entry_broken",
        "client_entry_other_build", "catalog_unreadable", "catalog_entry_invalid", "catalog_not_registered",
        "catalog_not_allowed", "catalog_command_changed", "catalog_paused", "catalog_empty",
        "deployment_below_pane", "socket_stale", "live_app_other_build",
    ] + xcodeIDs + policyIDs + markIDs + shippingIDs

    public static func run(_ inputs: DoctorInputs) -> [Finding] {
        var findings: [Finding] = []
        let files = FileManager.default

        // Toolchain.
        if let swift = inputs.run("/usr/bin/env", ["swift", "--version"], [:]), swift.status == 0 {
            let line = (swift.stdout + swift.stderr).split(separator: "\n").first.map(String.init) ?? "swift"
            findings.append(Finding("swift", .ok, "swift", line))
        } else {
            findings.append(Finding("swift_missing", .failure, "swift", "No Swift toolchain answers `swift --version`.",
                                    fix: "Install Xcode, or run: xcode-select --install"))
        }

        // The CLI itself.
        if inputs.ergon.contains("/.build/") {
            findings.append(Finding("ergon_in_build_folder", .warning, "ergon",
                                    "\(inputs.ergonVersion) runs from a build folder: \(inputs.ergon). A client entry would break at the next clean.",
                                    fix: "Install it: ./scripts/install.sh"))
        } else {
            findings.append(Finding("ergon", .ok, "ergon", "\(inputs.ergonVersion) at \(inputs.ergon)"))
        }

        // Project and manifest.
        var manifest: ErgonManifest?
        var binary = inputs.binary
        var shipping: ShippingFacts?
        let workspace = try? Workspace(root: inputs.project)
        if let workspace {
            let names = (try? files.contentsOfDirectory(atPath: workspace.root)) ?? []
            // An .xcodeproj at the root, or the one a folder below holds, as ergon add finds it.
            let xcode = names.filter { $0.hasSuffix(".xcodeproj") }.sorted() + (workspace.findXcodeProject().map { [$0] } ?? [])
            let isPackage = names.contains("Package.swift")
            if !isPackage, xcode.isEmpty {
                findings.append(Finding("no_project", .failure, "project", "No Package.swift or .xcodeproj in \(workspace.root).",
                                        fix: "Run this in the app's project folder, or pass --project <path>."))
            } else {
                findings.append(Finding("project", .ok, "project",
                                        (isPackage ? "Swift package" : "Xcode project \(xcode[0])") + " in \(workspace.root)"))
                do {
                    manifest = try workspace.loadManifest()
                    if let manifest {
                        let reads = manifest.actions.filter { $0.effect == .read }.count
                        findings.append(Finding("manifest", .ok, "ergon.json",
                                                "\(manifest.app): \(reads) read(s), \(manifest.actions.count - reads) write(s)"))
                    } else {
                        findings.append(Finding("no_manifest", .warning, "ergon.json", "None yet, so no tool is selected.",
                                                fix: "ergon scan, then ergon add <candidate-id> --read"))
                    }
                } catch {
                    findings.append(Finding("manifest_invalid", .failure, "ergon.json", describe(error),
                                            fix: "Fix ergon.json, or restore it from git."))
                }
            }
        } else {
            findings.append(Finding("no_project", .failure, "project", "No such folder: \(inputs.project).",
                                    fix: "Pass --project <path to the app's project>."))
        }

        if let workspace, findings.contains(where: { $0.id == "project" }) {
            findings += checkMarks(workspace, manifest: manifest)
        }

        if let workspace, let manifest {
            // Reads whose function shows signs of changing something, not accepted by the developer.
            if let report = try? workspace.scan(manifest) {
                for finding in EffectGate.findings(manifest, report: report) {
                    findings.append(Finding("read_with_effect", .warning, finding.tool, finding.summary,
                                            fix: "ergon add \(ReportRenderer.shellQuoted(finding.id)) --write"))
                }
            }
            // Generated files.
            do {
                let changes = try workspace.plan(manifest)
                if changes.isEmpty {
                    findings.append(Finding("generated", .ok, "generated files", "Match ergon.json and the current sources."))
                } else {
                    findings.append(Finding("generated_stale", .failure, "generated files",
                                            "Out of date: " + changes.map(\.path).joined(separator: ", "), fix: "ergon generate"))
                }
            } catch {
                findings.append(Finding("generated_refused", .failure, "generated files", describe(error),
                                        fix: "ergon generate shows the details; ergon add <id> confirms a changed function again."))
            }

            findings += checkDependency(workspace, manifest: manifest)
            findings += checkDeployment(workspace, manifest: manifest)
            findings += checkXcode(workspace, manifest: manifest)
            findings += checkXcodeBuild(workspace, manifest: manifest)

            // Built app.
            let xcodeBuild = xcodeBuilt(workspace, manifest: manifest)
            if binary == nil { binary = xcodeBuild?.binary }
            if binary == nil, manifest.target.kind == .swiftpm, let name = manifest.target.name,
               let bin = inputs.run("/usr/bin/env", ["swift", "build", "--show-bin-path", "--package-path", workspace.root], [:]),
               bin.status == 0 {
                binary = bin.stdout.trimmingCharacters(in: .whitespacesAndNewlines) + "/" + name
            }
            if let binary {
                if files.isExecutableFile(atPath: binary) {
                    findings.append(Finding("app", .ok, "built app", binary))
                    findings += checkBuiltApp(binary, manifest: manifest, inputs: inputs)
                    shipping = shippingFacts(binary: binary, manifest: manifest, workspace: workspace, inputs: inputs)
                    if let shipping { findings += shippingFindings(shipping) }
                } else {
                    let build = manifest.target.kind == .swiftpm ? "swift build --package-path \(workspace.root)" : xcodeBuild?.fix ?? "Build the app in Xcode."
                    findings.append(Finding("app_not_built", .failure, "built app", "No executable at \(binary).", fix: build))
                }
            } else {
                findings.append(Finding("app_binary_unknown", .skipped, "built app",
                                        "An Xcode build can be anywhere, so the app was not checked.",
                                        fix: "Pass --binary <\(manifest.app).app/Contents/MacOS/\(manifest.app)>"))
            }
            let socket = checkSocket(manifest: manifest, binary: binary, inputs: inputs)
            findings += socket
            findings += checkAccess(manifest: manifest, inputs: inputs)
            findings += checkActions(workspace, manifest: manifest, appOpen: socket.contains { $0.id == "live_app" }, inputs: inputs)
        }

        var catalog = checkCatalog(manifest: manifest, binary: binary, inputs: inputs)
        if let shipping { catalog = sandboxCatalog(catalog, facts: shipping) }
        findings += catalog
        if let manifest {
            let id = clientConfigName(manifest.app)
            findings += CatalogStore(directory: inputs.catalog).entries().0.filter { $0.id == id || $0.name == manifest.app }.flatMap(launchTarget)
        }
        findings += checkClients(manifest: manifest, binary: binary, inputs: inputs)
        if let shipping {
            for client in Client.allCases where inputs.environment.isInstalled(client) {
                let servers = (try? Connector.servers(client, environment: inputs.environment)) ?? [:]
                findings += nestedSandbox(Array(servers.values), client: client, facts: shipping)
            }
        }
        return findings
    }

    /// `<binary> mcp --check` prints one `tool<TAB>read|write` line per tool and exits 65 when
    /// a check the manifest asks for is missing from the app.
    /// An app that deploys below macOS 14 can use ErgonMCP, but not the access pane as it is.
    static func checkDeployment(_ workspace: Workspace, manifest: ErgonManifest) -> [Finding] {
        let notes = workspace.deploymentNotes(manifest)
        guard !notes.isEmpty else { return [] }
        return [Finding("deployment_below_pane", .warning, "deployment target",
                        "The access pane needs macOS 14; show it inside if #available(macOS 14, *). "
                            + "macOS 13 support was built and verified on macOS 27.2 only.",
                        fix: "Wrap the pane where you show it: if #available(macOS 14, *) { ErgonAccessView(...) }")]
    }

    private static func checkBuiltApp(_ binary: String, manifest: ErgonManifest, inputs: DoctorInputs) -> [Finding] {
        guard let output = inputs.run(binary, ["mcp", "--check"], ["ERGON_LOCAL": "1"]) else {
            return [Finding("mcp_check_timeout", .failure, "mcp --check", "\(binary) mcp --check did not finish.",
                            fix: "The app must call the generated entry before it opens any window. Run ergon generate and rebuild.")]
        }
        let warnings = output.stderr.split(separator: "\n").map(String.init).filter { $0.hasPrefix("warning: ") }
        if output.status == 65 {
            return [Finding("hook_missing", .failure, "mcp --check",
                            warnings.first ?? "A check ergon.json asks for is not in the app.",
                            fix: "Conform ErgonActions to the named ErgonCheck protocol, or run ergon add <id> --no-check.")]
        }
        guard output.status == 0 else {
            let reason = output.stderr.split(separator: "\n").last.map(String.init) ?? "exit \(output.status)"
            return [Finding("mcp_check_failed", .failure, "mcp --check", reason, fix: "Run ergon generate, rebuild, then try again.")]
        }
        var built: [String: String] = [:]
        for line in output.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t").map(String.init)
            if parts.count == 2 { built[parts[0]] = parts[1] }
        }
        let wanted = Dictionary(manifest.actions.map { ($0.name, $0.effect.rawValue) }, uniquingKeysWith: { $1 })
        if built != wanted {
            let missing = wanted.keys.filter { built[$0] == nil }.sorted()
            let extra = built.keys.filter { wanted[$0] == nil }.sorted()
            let changed = wanted.keys.filter { built[$0] != nil && built[$0] != wanted[$0] }.sorted()
            var parts: [String] = []
            if !missing.isEmpty { parts.append("not in the build: " + missing.joined(separator: ", ")) }
            if !extra.isEmpty { parts.append("only in the build: " + extra.joined(separator: ", ")) }
            if !changed.isEmpty { parts.append("read/write differs: " + changed.joined(separator: ", ")) }
            return [Finding("tools_mismatch", .failure, "mcp --check", "The built app is older than ergon.json (" + parts.joined(separator: "; ") + ").",
                            fix: "Rebuild the app.")]
        }
        var findings = [Finding("mcp_check", .ok, "mcp --check", "\(built.count) tool(s), same as ergon.json")]
        // A missing preview is not fatal: the sheet falls back to the tool name and arguments.
        findings += warnings.map {
            Finding("hook_missing", .warning, "mcp --check", String($0.dropFirst("warning: ".count)),
                    fix: "Add the conformance it names, or turn the hook off with ergon add <id> --no-preview.")
        }
        return findings
    }

    /// Writes run in the open app, reached over a socket in a private folder.
    private static func checkSocket(manifest: ErgonManifest, binary: String?, inputs: DoctorInputs) -> [Finding] {
        guard manifest.actions.contains(where: { $0.effect == .write }) else { return [] }
        var base = inputs.temporaryDirectory
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        let folder = base + "/ergon-\(inputs.userID)"
        var info = stat()
        guard lstat(folder, &info) == 0 else {
            return [Finding("app_not_running", .warning, "live app", "\(manifest.app) has not been opened yet, so writes are refused.",
                            fix: "Open \(manifest.app). Reads work while it is closed.")]
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == inputs.userID, info.st_mode & 0o077 == 0 else {
            return [Finding("socket_folder_unsafe", .failure, "live app",
                            "\(folder) must be a folder only you can open (mode 700). The app refuses to listen there.",
                            fix: "chmod 700 \(folder)")]
        }
        // The socket is named for the app's executable. With the built app known, only that
        // copy counts; without it, any copy of the app does.
        var socket: String?
        if let binary = inputs.binary {
            let own = folder + "/" + LiveSocketName.file(app: manifest.app, binary: binary)
            if lstat(own, &info) == 0 { socket = own }
        } else {
            socket = (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted()
                .first { LiveSocketName.isSocket($0, of: manifest.app) }.map { folder + "/" + $0 }
        }
        if let socket {
            // A file with nobody behind it is what an app leaves when it quits without cleaning up.
            guard inputs.socketAccepts(socket) else {
                return [Finding("socket_stale", .warning, "live app",
                                "\(socket) is there, but nothing listens on it: \(manifest.app) is not open (it quit without removing the file). Writes are refused.",
                                fix: "Open \(manifest.app). Reads work while it is closed.")]
            }
            // Another build listening at this project's path.
            let real = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
            if let binary, let owner = inputs.socketOwner(socket), real(owner) != real(binary) {
                return [Finding("live_app_other_build", .warning, "live app",
                                "An app listens at \(socket), but it is \(owner), not this project's build (\(binary)). Writes and live reads go to that app.",
                                fix: "Quit that \(manifest.app) and open this project's build.")]
            }
            return [Finding("live_app", .ok, "live app", "\(manifest.app) listens at \(socket). Writes ask in the app.")]
        }
        return [Finding("app_not_running", .warning, "live app", "\(manifest.app) is not open, so writes are refused.",
                        fix: "Open \(manifest.app). Reads work while it is closed.")]
    }

    private static func checkCatalog(manifest: ErgonManifest?, binary: String?, inputs: DoctorInputs) -> [Finding] {
        let store = CatalogStore(directory: inputs.catalog)
        let (apps, problems) = store.entries()
        var findings = problems.map { Finding("catalog_entry_invalid", .warning, "catalog", $0, fix: "Open the app again, or delete the file.") }
        let list: AllowList
        do { list = try store.allowList() } catch {
            return findings + [Finding("catalog_unreadable", .failure, "catalog", describe(error),
                                       fix: "Fix or delete \(inputs.catalog.path(percentEncoded: false))/allowed.json")]
        }
        let statuses = CatalogPolicy.status(entries: apps, list: list)
        guard let manifest else {
            let allowed = statuses.filter { $0.state == .allowed }.count
            if apps.isEmpty {
                findings.append(Finding("catalog_empty", .warning, "catalog", "No app has registered yet.",
                                        fix: "Open an app built with Ergon, or run ergon catalog register <binary>."))
            } else {
                findings.append(Finding("catalog", .ok, "catalog", "\(apps.count) app(s) registered, \(allowed) allowed"))
            }
            return findings
        }
        let id = clientConfigName(manifest.app)
        guard let status = statuses.first(where: { $0.entry.id == id || $0.entry.name == manifest.app }) else {
            let register = binary.map { "ergon catalog register \($0)" } ?? "Open \(manifest.app) once, or run ergon catalog register <binary>."
            return findings + [Finding("catalog_not_registered", .warning, "catalog",
                                       "\(manifest.app) is not in the catalog, so the single `ergon` entry does not serve it.", fix: register)]
        }
        switch status.state {
        case .allowed:
            let allowed = status.tools.filter { !$0.allowedFor.isEmpty }.count
            findings.append(Finding("catalog", .ok, "catalog", "\(status.entry.id) allowed: \(allowed) of \(status.tools.count) tool(s)"))
            findings += checkGrants(status, manifest: manifest)
            for client in status.pausedFor {
                let who = client == AppStatus.anyClient ? "" : " --client \(client)"
                findings.append(Finding("catalog_paused", .warning, "catalog",
                                        "\(status.entry.id) is paused for \(client == AppStatus.anyClient ? "any client" : client): its grant serves nothing.",
                                        fix: "ergon catalog resume \(status.entry.id)\(who)"))
            }
        case .notAllowed:
            findings.append(Finding("catalog_not_allowed", .warning, "catalog", "\(status.entry.id) is registered but not allowed.",
                                    fix: "ergon catalog allow \(status.entry.id)"))
        case .commandChanged:
            // `accept` refuses a grant that opens the app for a write when this copy cannot be
            // opened, so then the fix is advice, never a command `--fix` would run and fail.
            let grants = [list.apps[status.entry.id]].compactMap { $0 } + list.clients.values.compactMap { $0[status.entry.id] }
            let launchLost = status.entry.launchTarget == nil && grants.contains { $0.launch != nil }
            findings.append(Finding("catalog_command_changed", .warning, "catalog",
                                    "\(status.entry.id) registered again from another path, so its grant no longer applies.",
                                    fix: launchLost
                                        ? "Run ergon catalog doctor: a grant that opens \(status.entry.id) for a write cannot follow this copy, which registers no live socket."
                                        : "ergon catalog accept \(status.entry.id)"))
        }
        return findings
    }

    private static func checkClients(manifest: ErgonManifest?, binary: String?, inputs: DoctorInputs) -> [Finding] {
        let appName = manifest.map { clientConfigName($0.app) }
        return Client.allCases.map { client in
            let subject = client.displayName
            guard inputs.environment.isInstalled(client) else {
                return Finding("client_not_installed", .skipped, subject, "Not found on this Mac.")
            }
            let servers: [String: ServerEntry]
            do { servers = try Connector.servers(client, environment: inputs.environment) } catch {
                return Finding("client_config_invalid", .failure, subject, describe(error),
                               fix: "Fix the file by hand. ergon connect will not edit a file it cannot read.")
            }
            // Only entries of the form ergon connect writes. A server of the user's own that
            // happens to carry the app's name (run through npx, say) is not judged or repaired.
            let mine = servers.values.filter { $0.isErgons && ($0.isCatalog || $0.name == appName || (binary != nil && $0.command == binary)) }
                .sorted { $0.name < $1.name }
            guard !mine.isEmpty else {
                let taken = appName.flatMap { servers[$0] }.map { " A server named \"\($0.name)\" is there, but Ergon did not write it, so it is left alone." } ?? ""
                return Finding("client_entry_missing", .warning, subject, "No Ergon entry.\(taken)", fix: "ergon connect \(client.rawValue)")
            }
            if let broken = mine.first(where: { !FileManager.default.isExecutableFile(atPath: $0.command) }) {
                return Finding("client_entry_broken", .failure, subject,
                               "Entry \"\(broken.name)\" starts \(broken.command), which is not there.",
                               fix: "ergon connect \(client.rawValue)" + (broken.isCatalog ? "" : " --per-app"))
            }
            if let binary, let other = mine.first(where: { !$0.isCatalog && $0.command != binary }) {
                return Finding("client_entry_other_build", .warning, subject,
                               "Entry \"\(other.name)\" starts \(other.command), not the build checked here.",
                               fix: "ergon connect \(client.rawValue) --per-app")
            }
            let names = mine.map { $0.isCatalog ? "\"\($0.name)\" (catalog)" : "\"\($0.name)\"" }.joined(separator: ", ")
            var note = ""
            if client == .codex, mine.contains(where: \.isCatalog),
               let text = try? String(contentsOf: inputs.environment.configFile(for: client), encoding: .utf8),
               !TOMLConfig.isFeatureOn(TOMLConfig.liveListFeature, in: text) {
                // Not a fault: Codex ships this feature off.
                note = ". An open session does not see a newly allowed app: start a new one, or run ergon connect codex --live-list"
            }
            return Finding("client", .ok, subject, "Entry \(names)\(note)")
        }
    }

    private static func describe(_ error: Error) -> String {
        String(describing: error)
    }

    /// Aligned text, one finding per line, with its fix under it.
    public static func render(_ findings: [Finding]) -> String {
        let width = findings.map(\.subject.count).max() ?? 0
        var lines: [String] = []
        for finding in findings {
            let mark = switch finding.status { case .ok: "ok  "; case .warning: "warn"; case .failure: "FAIL"; case .skipped: "skip" }
            let subject = finding.subject.padding(toLength: width, withPad: " ", startingAt: 0)
            let named = finding.status == .ok ? "" : "  [\(finding.id)]"
            lines.append("\(mark)  \(subject)  \(finding.detail)\(named)")
            if let fix = finding.fix, finding.status != .ok {
                lines.append("      " + String(repeating: " ", count: width) + "  Fix: \(fix)")
            }
        }
        let failures = findings.filter { $0.status == .failure }.count
        let warnings = findings.filter { $0.status == .warning }.count
        lines.append("")
        lines.append(failures == 0 && warnings == 0 ? "Everything checked is fine." : "\(failures) failure(s), \(warnings) warning(s).")
        return lines.joined(separator: "\n")
    }
}

/// Who listens on a Unix socket.
public enum SocketOwner {
    /// The executable path of the process that accepts on `path`, or nil when nothing accepts,
    /// the path is too long for a socket address, or the system does not say.
    @Sendable public static func executable(_ path: String) -> String? {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
