@testable import ErgonConnect
import ErgonCatalog
import Foundation
import Testing

@Suite("ergon doctor: sandbox and signing")
struct DoctorShippingTests {
    private func facts(_ signature: AppSignature, binary: String = "/Applications/Notes.app/Contents/MacOS/Notes") -> ShippingFacts {
        ShippingFacts(app: "Notes", binary: binary, bundleID: "dev.example.notes.with.a.long.bundle.identifier", signature: signature,
                      home: "/Users/someone", userID: 501)
    }
    private let good = AppSignature(signed: true, entitlements: ["com.apple.security.app-sandbox": true], hardenedRuntime: true, timestamp: true)

    @Test func codesignOutputIsRead() {
        let details = """
        Executable=/x/Notes.app/Contents/MacOS/Notes
        CodeDirectory v=20500 size=1234 flags=0x10002(adhoc,runtime) hashes=10+7 location=embedded
        Signature=adhoc
        """
        let xml = Data(#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.get-task-allow</key><true/></dict></plist>"#.utf8)
        let signature = AppSignature.parse(details: details, entitlementsXML: xml)
        #expect(signature == AppSignature(signed: true, entitlements: ["com.apple.security.app-sandbox": true, "com.apple.security.get-task-allow": true],
                                          adhoc: true, hardenedRuntime: true, timestamp: false))
        #expect(AppSignature.parse(details: "Notes.app: code object is not signed at all", entitlementsXML: Data()).signed == false)
        let shipped = AppSignature.parse(details: "CodeDirectory v=20500 flags=0x10000(runtime)\nTimestamp=18 Dec 2026 at 21:00:00", entitlementsXML: Data())
        #expect(shipped.hardenedRuntime && shipped.timestamp && !shipped.adhoc && shipped.entitlements.isEmpty)
    }

    @Test func aSignedSandboxedReleaseBuildOnlySaysWhereItsReceiptsAre() {
        let found = Doctor.shippingFindings(facts(good))
        #expect(found.map(\.id) == ["sandbox_container_receipts"])
        #expect(found[0].status == .ok)
        #expect(found[0].detail.contains("/Users/someone/Library/Containers/dev.example.notes.with.a.long.bundle.identifier/Data/Library/Application Support/Notes/Ergon"))
    }

    @Test func signingStatesAreWarningsOnAReleaseBuildAndHintsOnADebugBuild() {
        var project = facts(AppSignature(signed: true, entitlements: [:], adhoc: true))
        project.projectSetsEntitlements = true
        #expect(Doctor.shippingFindings(project).map(\.id) == ["entitlements_dropped", "hardened_runtime_off", "no_timestamp"])
        #expect(Doctor.shippingFindings(project).allSatisfy { $0.status == .warning && $0.fix != nil })

        let debug = facts(AppSignature(signed: true, entitlements: ["com.apple.security.get-task-allow": true], adhoc: true),
                          binary: "/Users/someone/App/.build/xcode/Debug/Notes.app/Contents/MacOS/Notes")
        let hints = Doctor.shippingFindings(debug)
        #expect(hints.map(\.id) == ["get_task_allow", "hardened_runtime_off", "no_timestamp"])
        // Nothing to fix yet: a hint never fails doctor and never counts as a warning.
        #expect(hints.allSatisfy { $0.status == .ok && $0.detail.hasPrefix("Hint, for the release build:") })

        // The project asks for the sandbox but this build does not have it: said as a hint, not as this build's state.
        project.projectSandboxed = true
        let hint = Doctor.shippingFindings(project).first { $0.id == "sandbox_container_receipts" }
        #expect(hint?.detail.hasPrefix("Hint: the project turns the App Sandbox on, but this build is not sandboxed.") == true)

        // An unsigned build has no signature to judge.
        #expect(Doctor.shippingFindings(facts(AppSignature(signed: false))).isEmpty)
    }

    @Test func aLongContainerSocketFailsOnlyWithAnErgonThatCannotBindIt() {
        var old = facts(good)
        old.ergonBindsLongSockets = false
        #expect(Doctor.shippingFindings(old).contains { $0.id == "old_ergon_long_socket" && $0.status == .failure })
        var current = facts(good)
        current.ergonBindsLongSockets = true
        #expect(!Doctor.shippingFindings(current).contains { $0.id == "old_ergon_long_socket" })
        // Not known (a repository dependency): nothing is claimed.
        #expect(!Doctor.shippingFindings(facts(good)).contains { $0.id == "old_ergon_long_socket" })
        // A short path fits whatever the Ergon.
        var short = ShippingFacts(app: "N", binary: "/Applications/N.app/Contents/MacOS/N", bundleID: "a.b", signature: good, home: "/Users/s", userID: 501)
        short.ergonBindsLongSockets = false
        #expect(!Doctor.shippingFindings(short).contains { $0.id == "old_ergon_long_socket" })
    }

    @Test func aSandboxedAppIsToldToRegisterWithTheCommand() {
        let before = [Finding("catalog_not_registered", .warning, "catalog", "Notes is not in the catalog.", fix: "Open Notes once.")]
        let after = Doctor.sandboxCatalog(before, facts: facts(good))
        #expect(after.map(\.id) == ["sandbox_catalog_register"])
        #expect(after[0].fix == "ergon catalog register /Applications/Notes.app/Contents/MacOS/Notes")
        // The fix is a command `ergon doctor --fix` can run.
        #expect(DoctorFix.plan(after, project: "/p", clients: false).repairs.map(\.command) == [["ergon", "catalog", "register", "/Applications/Notes.app/Contents/MacOS/Notes"]])
        #expect(Doctor.sandboxCatalog(before, facts: facts(AppSignature(signed: true))) == before)
    }

    @Test func aClientThatWrapsTheSandboxedAppInASandboxIsNamed() {
        let binary = "/Applications/Notes.app/Contents/MacOS/Notes"
        let servers = [
            ServerEntry(name: "notes", command: "/usr/bin/sandbox-exec", args: ["-p", "(version 1)(allow default)", binary, "mcp"]),
            ServerEntry(name: "plain", command: binary, args: ["mcp"]),
        ]
        let found = Doctor.nestedSandbox(servers, client: .codex, facts: facts(good))
        #expect(found.map(\.id) == ["nested_sandbox_client"] && found[0].status == .failure && found[0].detail.contains("\"notes\""))
        #expect(Doctor.nestedSandbox(servers, client: .codex, facts: facts(AppSignature(signed: true))).isEmpty)
        // Found on the real sandboxed fixture: the entry said /private/tmp/..., doctor held /tmp/...
        let other = [ServerEntry(name: "notes", command: "/usr/bin/sandbox-exec", args: ["-p", "(version 1)", "/private/tmp/x/Notes", "mcp"])]
        #expect(Doctor.nestedSandbox(other, client: .codex, facts: facts(good, binary: "/tmp/x/Notes")).map(\.id) == ["nested_sandbox_client"])
    }

    @Test func anAppRegisteredFromATemporaryFolderGetsAHint() {
        var entry = AppEntry(id: "notes", name: "Notes", command: ["/private/tmp/b/Notes.app/Contents/MacOS/Notes", "mcp"], tools: [])
        entry.appPath = "/private/tmp/b/Notes.app"
        #expect(Doctor.launchTarget(entry).map(\.id) == ["launch_target_under_tmp"])
        #expect(Doctor.launchTarget(entry)[0].status == .ok)
        entry.appPath = "/Applications/Notes.app"
        #expect(Doctor.launchTarget(entry).isEmpty)
    }
}
