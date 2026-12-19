import ErgonAdd
import ErgonCatalog
import ErgonVerify
import Foundation

/// What `codesign` says about a built app, reduced to what the shipping checks read.
public struct AppSignature: Sendable, Equatable {
    public var signed: Bool
    /// The entitlements in the signature. Empty when it carries none.
    public var entitlements: [String: Bool]
    public var adhoc: Bool
    public var hardenedRuntime: Bool
    public var timestamp: Bool

    public init(signed: Bool, entitlements: [String: Bool] = [:], adhoc: Bool = false, hardenedRuntime: Bool = false, timestamp: Bool = false) {
        self.signed = signed
        self.entitlements = entitlements
        self.adhoc = adhoc
        self.hardenedRuntime = hardenedRuntime
        self.timestamp = timestamp
    }

    public var sandboxed: Bool { entitlements["com.apple.security.app-sandbox"] == true }

    /// From `codesign -dvv` (its stderr) and `codesign -d --entitlements - --xml` (its stdout).
    public static func parse(details: String, entitlementsXML: Data) -> AppSignature {
        var signature = AppSignature(signed: details.contains("CodeDirectory"))
        if let flags = details.split(separator: "\n").first(where: { $0.contains("flags=") }) {
            signature.adhoc = flags.contains("adhoc")
            signature.hardenedRuntime = flags.contains("runtime")
        }
        if details.contains("Signature=adhoc") { signature.adhoc = true }
        signature.timestamp = details.contains("Timestamp=")
        if let plist = try? PropertyListSerialization.propertyList(from: entitlementsXML, format: nil) as? [String: Any] {
            for (key, value) in plist { if let flag = value as? Bool { signature.entitlements[key] = flag } }
        }
        return signature
    }
}

/// The facts the shipping checks judge. Gathered once, so the judging has no I/O and is tested as it is.
public struct ShippingFacts: Sendable, Equatable {
    public var app: String
    public var binary: String
    public var bundleID: String?
    public var signature: AppSignature
    /// The Xcode project names an entitlements file for the target.
    public var projectSetsEntitlements = false
    /// The project turns the App Sandbox on, whatever the built signature says.
    public var projectSandboxed = false
    public var home: String
    public var userID: UInt32
    /// The app builds against a local Ergon checkout that predates long socket paths. nil: not known.
    public var ergonBindsLongSockets: Bool?

    public init(app: String, binary: String, bundleID: String?, signature: AppSignature, home: String, userID: UInt32) {
        self.app = app
        self.binary = binary
        self.bundleID = bundleID
        self.signature = signature
        self.home = home
        self.userID = userID
    }

    /// A build folder's Debug product. Signing is judged as a hint there and as a warning elsewhere.
    public var isDebugBuild: Bool { binary.contains("/Debug/") || binary.contains("/debug/") }
    /// This build runs sandboxed. The project asking for it is not enough: a signature without entitlements is not sandboxed.
    public var sandboxed: Bool { signature.sandboxed }
    public var container: String? { bundleID.map { "\(home)/Library/Containers/\($0)/Data" } }
}

extension Doctor {
    static let shippingIDs = [
        "sandbox_container_receipts", "sandbox_catalog_register", "old_ergon_long_socket", "get_task_allow",
        "entitlements_dropped", "hardened_runtime_off", "no_timestamp", "nested_sandbox_client", "launch_target_under_tmp",
    ]

    /// Sandbox and signing states of the built app. See docs/shipping.md.
    public static func shippingFindings(_ facts: ShippingFacts) -> [Finding] {
        var findings: [Finding] = []
        let subject = "shipping"
        /// A signing state: a warning on a build meant to ship, a hint on a Debug build.
        func signing(_ id: String, _ detail: String, fix: String) {
            findings.append(facts.isDebugBuild
                ? Finding(id, .ok, subject, "Hint, for the release build: " + detail + " " + fix)
                : Finding(id, .warning, subject, detail, fix: fix))
        }
        if facts.sandboxed, let container = facts.container {
            let receipts = "\(container)/Library/Application Support/\(facts.app)/Ergon"
            findings.append(Finding("sandbox_container_receipts", .ok, subject,
                                    "Sandboxed. Its receipts are in its container: \(receipts). Read them with ergon log --dir '\(receipts)'"))
            // The path the app's live socket gets, which an older Ergon passed whole to bind().
            let socket = "\(container)/tmp/ergon-\(facts.userID)/" + LiveSocketName.file(app: facts.app, binary: facts.binary)
            if facts.ergonBindsLongSockets == false, socket.utf8.count >= 104 {
                findings.append(Finding("old_ergon_long_socket", .failure, subject,
                                        "The live socket path is \(socket.utf8.count) bytes and a socket path holds 103, so with this Ergon checkout the live server does not start and writes are refused.",
                                        fix: "Update the Ergon checkout the app builds against, then rebuild."))
            }
        }
        if !facts.sandboxed, facts.projectSandboxed, let container = facts.container {
            findings.append(Finding("sandbox_container_receipts", .ok, subject,
                                    "Hint: the project turns the App Sandbox on, but this build is not sandboxed. The sandboxed build keeps its receipts in \(container)/Library/Application Support/\(facts.app)/Ergon and needs ergon catalog register after each install."))
        }
        guard facts.signature.signed else { return findings }
        if facts.signature.entitlements["com.apple.security.get-task-allow"] == true {
            signing("get_task_allow", "The signature has get-task-allow, which the notary service refuses.",
                    fix: "Export a Developer ID archive; Xcode's Sign to Run Locally adds it, also in Release.")
        }
        if facts.projectSetsEntitlements, facts.signature.entitlements.isEmpty {
            signing("entitlements_dropped", "The project sets an entitlements file, but the built signature has none, the sandbox included.",
                    fix: "Sign again with --entitlements <file>, or let Xcode sign.")
        }
        if !facts.signature.hardenedRuntime {
            signing("hardened_runtime_off", "The signature has no hardened runtime, which notarization needs.",
                    fix: "Set ENABLE_HARDENED_RUNTIME = YES. Ergon needs no exception entitlement.")
        }
        if facts.signature.adhoc || !facts.signature.timestamp {
            signing("no_timestamp", facts.signature.adhoc ? "The signature is ad hoc, so it has no timestamp and no identity."
                : "The signature has no secure timestamp.", fix: "Sign with a Developer ID identity and --timestamp.")
        }
        return findings
    }

    /// A sandboxed app cannot write the shared catalog, so "open the app once" does not register it.
    static func sandboxCatalog(_ findings: [Finding], facts: ShippingFacts) -> [Finding] {
        guard facts.sandboxed else { return findings }
        return findings.map { finding in
            guard finding.id == "catalog_not_registered" else { return finding }
            return Finding("sandbox_catalog_register", .warning, finding.subject,
                           "\(facts.app) is sandboxed and cannot write the shared catalog itself, so opening it does not register it.",
                           fix: "ergon catalog register \(facts.binary)")
        }
    }

    /// A client entry that starts the sandboxed app inside another sandbox: the app's own sandbox set up then crashes.
    static func nestedSandbox(_ servers: [ServerEntry], client: Client, facts: ShippingFacts) -> [Finding] {
        guard facts.sandboxed else { return [] }
        // The same file can be spelled /tmp/... or /private/tmp/...: compare where the paths lead.
        func resolved(_ path: String) -> String {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            for folder in ["/tmp", "/var", "/etc"] where real.hasPrefix("/private" + folder + "/") { return String(real.dropFirst("/private".count)) }
            return real
        }
        let binary = resolved(facts.binary)
        return servers.filter { server in
            (server.command as NSString).lastPathComponent == "sandbox-exec" && server.args.contains { $0.hasPrefix("/") && resolved($0) == binary }
        }.map {
            Finding("nested_sandbox_client", .failure, client.displayName,
                    "Entry \"\($0.name)\" starts the sandboxed \(facts.app) under sandbox-exec. Its own sandbox set up crashes there (SIGTRAP).",
                    fix: "Start it without the wrapper: ergon connect \(client.rawValue) --per-app")
        }
    }

    /// LaunchServices resolves no bundle id for an app under a temporary folder.
    static func launchTarget(_ entry: AppEntry) -> [Finding] {
        guard let path = entry.appPath, ["/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/"].contains(where: path.hasPrefix) else { return [] }
        return [Finding("launch_target_under_tmp", .ok, "catalog",
                        "Hint: \(entry.id) is registered from \(path). Its bundle id does not resolve under a temporary folder, so --launch opens it by this path; register the installed copy before shipping.")]
    }

    /// Reads the built app's signature and project settings. nil when the binary is not inside an app bundle.
    static func shippingFacts(binary: String, manifest: ErgonManifest, workspace: Workspace, inputs: DoctorInputs) -> ShippingFacts? {
        guard let range = binary.range(of: ".app/Contents/MacOS/", options: .backwards) else { return nil }
        let app = String(binary[..<range.lowerBound]) + ".app"
        guard let details = inputs.run("/usr/bin/codesign", ["-dvv", app], [:]) else { return nil }
        let xml = inputs.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app], [:])
        let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        var facts = ShippingFacts(
            app: manifest.app, binary: binary, bundleID: info?["CFBundleIdentifier"] as? String,
            signature: .parse(details: details.stderr + details.stdout, entitlementsXML: Data((xml?.stdout ?? "").utf8)),
            home: inputs.accountHome ?? inputs.environment.home.path(percentEncoded: false).trimmingSuffix("/"), userID: inputs.userID)
        if let project = manifest.target.project,
           let text = try? String(contentsOfFile: workspace.root + "/" + project + "/project.pbxproj", encoding: .utf8) {
            facts.projectSetsEntitlements = text.contains("CODE_SIGN_ENTITLEMENTS")
            facts.projectSandboxed = text.contains("ENABLE_APP_SANDBOX = YES")
        }
        if let path = manifest.ergon.path {
            let checkout = path.hasPrefix("/") ? path : workspace.root + "/" + path
            if let source = try? String(contentsOfFile: checkout + "/Sources/ErgonMCP/LiveSocket.swift", encoding: .utf8) {
                facts.ergonBindsLongSockets = source.contains("socketPathCapacity")
            }
        }
        return facts
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self }
}
