import ErgonMCP
import Foundation
import Testing

@testable import ErgonAccess

/// The pane repeats the catalog's rules from its two files. The entry is written by the real
/// `CatalogEntry`; the allowlist is the shape `ergon catalog allow` writes (Tools, `AllowList`).
@Suite struct CatalogAccessTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-catalog-\(UUID().uuidString)")
    let command = ["/Applications/Timesheet.app/Contents/MacOS/Timesheet", "mcp"]

    private func register() throws {
        try CatalogEntry(
            name: "Timesheet", command: command,
            tools: [
                .init(name: "hoursLogged", effect: "read", description: ""),
                .init(name: "invoiceTotal", effect: "read", description: ""),
                .init(name: "logWork", effect: "write", description: ""),
            ]
        ).register(in: directory)
    }

    private func allow(_ json: String) throws {
        try Data(json.utf8).write(to: directory.appending(path: "allowed.json"))
    }

    private func read() -> CatalogAccess { CatalogAccess.read(appName: "Timesheet", directory: directory) }

    @Test func anAppThatNeverRegisteredOrWasNeverAllowedSharesNothing() throws {
        #expect(read().state == .notRegistered)
        try register()
        #expect(read().state == .notAllowed)
        try allow(#"{"format":1,"apps":{"other-app":{"command":["/x","mcp"],"tools":{"a":"read"}}}}"#)
        #expect(read().state == .notAllowed)
    }

    @Test func eachClientGrantIsListedWithOnlyTheToolsItServes() throws {
        try register()
        let cmd = #"["/Applications/Timesheet.app/Contents/MacOS/Timesheet","mcp"]"#
        try allow(
            """
            {"format":1,
             "apps":{"timesheet":{"command":\(cmd),"tools":{"hoursLogged":"read","invoiceTotal":"read","logWork":"write"}}},
             "clients":{"codex":{"timesheet":{"command":\(cmd),"tools":{"hoursLogged":"read","logWork":"read","gone":"read"}}}}}
            """)
        let access = read()
        #expect(access.state == .allowed)
        #expect(access.grants.map(\.client) == [nil, "codex"])
        #expect(access.grants[0].coversAll)
        // logWork was allowed as a read and is now a write, and `gone` is no longer registered.
        #expect(access.grants[1].tools == ["hoursLogged"])
        #expect(!access.grants[1].coversAll)
    }

    @Test func aGrantForAnotherExecutableServesNothing() throws {
        try register()
        try allow(#"{"format":1,"apps":{"timesheet":{"command":["/tmp/Timesheet","mcp"],"tools":{"hoursLogged":"read"}}}}"#)
        #expect(read() == CatalogAccess(state: .commandChanged))
    }

    /// `allow --launch` pins how the app is opened. The row says so only while the entry still
    /// names the same bundle id, app path and socket, as the catalog itself requires.
    @Test func aGrantOpensTheAppOnlyWhileItsLaunchTargetIsTheRegisteredOne() throws {
        func write(socket: String) throws {
            try CatalogEntry(
                name: "Timesheet", command: command, tools: [.init(name: "logWork", effect: "write", description: "")],
                bundleID: "com.example.Timesheet", appPath: "/Applications/Timesheet.app", socket: socket
            ).register(in: directory)
        }
        try write(socket: "/tmp/live.sock")
        let cmd = #"["/Applications/Timesheet.app/Contents/MacOS/Timesheet","mcp"]"#
        let launch = #"{"appPath":"/Applications/Timesheet.app","bundleID":"com.example.Timesheet","socket":"/tmp/live.sock"}"#
        try allow(
            """
            {"format":1,"apps":{"timesheet":{"command":\(cmd),"tools":{"logWork":"write"},"launch":\(launch)}},
             "clients":{"codex":{"timesheet":{"command":\(cmd),"tools":{"logWork":"write"}}}}}
            """)
        #expect(read().grants.map(\.opensApp) == [true, false])
        try write(socket: "/tmp/other.sock")
        #expect(read().grants.map(\.opensApp) == [false, false])
    }

    /// A paused grant (`ergon catalog pause`, the menu bar) is listed as paused, not as sharing.
    @Test func aPausedGrantIsShownAsPaused() throws {
        try register()
        let cmd = #"["/Applications/Timesheet.app/Contents/MacOS/Timesheet","mcp"]"#
        try allow(
            """
            {"format":1,"apps":{"timesheet":{"command":\(cmd),"tools":{"hoursLogged":"read"}}},
             "clients":{"codex":{"timesheet":{"command":\(cmd),"paused":true,"tools":{"hoursLogged":"read"}}}}}
            """)
        #expect(read().grants.map(\.paused) == [false, true])
    }

    /// Format 1 may gain optional keys, such as a grant's `launch`. They must not hide the grant.
    @Test func keysThePaneDoesNotKnowAreIgnored() throws {
        try register()
        try allow(
            """
            {"format":1,"future":true,"apps":{"timesheet":{
              "command":["/Applications/Timesheet.app/Contents/MacOS/Timesheet","mcp"],"tools":{"hoursLogged":"read"},
              "launch":{"bundleID":"com.example.Timesheet","appPath":"/Applications/Timesheet.app","socket":"/tmp/s"}}}}
            """)
        #expect(read().grants.map(\.tools) == [["hoursLogged"]])
    }

    @Test func aDamagedOrNewerAllowlistIsNotGuessedAt() throws {
        try register()
        try allow("{not json")
        #expect(read().state == .unreadable)
        try allow(#"{"format":2,"apps":{}}"#)
        #expect(read().state == .unreadable)
    }
}
