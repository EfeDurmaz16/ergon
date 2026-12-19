#if canImport(Darwin)
import Foundation
import Testing
@testable import ErgonMCP

// The live socket is named for the app and for its executable, so two copies of an app with one
// name (a debug build and the installed one, a scratch copy) never answer for each other.

@MainActor
struct LiveSocketNameTests {
    private func folder() throws -> URL {
        let base = URL(filePath: "/tmp/ergon-name-\(UInt32.random(in: 0..<UInt32.max))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func server() throws -> MCPServer {
        try MCPServer(actions: [DynamicTool(name: "ping", description: "Ping", arguments: [], effect: .read, run: { _ in "pong" })], exposing: ["ping"], allowingWrites: [], receiptsURL: URL.temporaryDirectory.appending(path: "ergon-name-\(UUID()).jsonl")) { _ in false }
    }

    @Test func theNameHoldsAKeyOfTheExecutable() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        // The same rule as LiveSocketName in the tools package, which has this vector too.
        #expect(LiveSocket.key(forExecutable: "/x/MyApp") == "01e42810")
        let debug = try LiveSocket.path(for: "My App!", in: base, executable: "/Build/Debug/MyApp")
        let installed = try LiveSocket.path(for: "My App!", in: base, executable: "/Applications/MyApp")
        #expect(debug != installed)
        #expect(debug.hasSuffix("/ergon-\(getuid())/MyApp-\(LiveSocket.key(forExecutable: "/Build/Debug/MyApp")).sock"))
        // Without an executable it is this process's own, the same on every call.
        #expect(try LiveSocket.path(for: "My App!", in: base) == (try LiveSocket.path(for: "My App!", in: base, executable: LiveSocket.ownExecutable)))
    }

    /// The tools package has its own copy of the rule (`LiveSocketName`), pinned by these same rows.
    @Test func theRuleIsTheOneTheToolsPackageHas() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let rows = [
            ("Timesheet", "/Applications/Timesheet.app/Contents/MacOS/Timesheet", "Timesheet-2fe0fd0c.sock"),
            ("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "/x/Long", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA-f2e43c6f.sock"),
            ("Défteri 📓", "/Users/é/Défteri.app/Contents/MacOS/Défteri", "Dfteri-6d121e03.sock"),
            ("日本", "/x/n", "app-2636cb6e.sock"),
        ]
        for (name, executable, file) in rows {
            #expect(try LiveSocket.path(for: name, in: base, executable: executable).hasSuffix("/ergon-\(getuid())/" + file))
        }
        // Links are resolved as Foundation resolves them.
        #expect(LiveSocket.key(forExecutable: "/private/tmp") == "e9671acd" && LiveSocket.key(forExecutable: "/tmp") == "e9671acd")
    }

    @Test func theCopyFileIsWhatOtherToolsRead() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let live = try server().serveOverSocket(named: "Desk", in: base)
        defer { live.stop() }
        let file = String(live.path.dropLast(".sock".count)) + ".copy"
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: file))) as? [String: Any])
        #expect(Set(object.keys) == ["executable", "size"])
        #expect(object["executable"] as? String == LiveSocket.ownExecutable && (object["size"] as? Int ?? 0) > 0)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
    }

    @Test func aRunningCopyIsFoundAndSaysWhereItIs() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let installed = try LiveSocket.path(for: "Desk", in: base, executable: "/Applications/Desk.app/Contents/MacOS/Desk")
        #expect(LiveSocket.otherCopy(of: "Desk", besides: installed) == nil)

        // This process serves as "the debug build".
        let live = try server().serveOverSocket(named: "Desk", in: base)
        let found = try #require(LiveSocket.otherCopy(of: "Desk", besides: installed))
        #expect(found.socket == live.path)
        #expect(found.copy?.executable == LiveSocket.ownExecutable)
        // Its own relay has nothing else to find, and an app whose name only starts the same is another app.
        #expect(LiveSocket.otherCopy(of: "Desk", besides: live.path) == nil)
        let pro = try server().serveOverSocket(named: "Desk-Pro", in: base)
        #expect(LiveSocket.otherCopy(of: "Desk", besides: live.path) == nil)
        pro.stop()

        // A copy that quit leaves nothing behind, and a socket file nobody answers is not a copy.
        live.stop()
        #expect(!FileManager.default.fileExists(atPath: live.path))
        #expect(!FileManager.default.fileExists(atPath: LiveSocket.Copy.file(for: live.path)))
        FileManager.default.createFile(atPath: live.path, contents: nil)
        #expect(LiveSocket.otherCopy(of: "Desk", besides: installed) == nil)
        // The file a crash left is replaced by the next launch, not refused.
        let next = try server().serveOverSocket(named: "Desk", in: base)
        #expect(next.path == live.path && LiveSocket.otherCopy(of: "Desk", besides: installed)?.socket == live.path)
        next.stop()
    }

    @Test func onlyTheSameAppMovedByGatekeeperIsTakenForThisOne() {
        let own = LiveSocket.Copy(executable: "/Users/me/Downloads/Desk.app/Contents/MacOS/Desk", size: 4096)
        let moved = "/private/var/folders/ab/T/AppTranslocation/0F3A/d/Desk.app/Contents/MacOS/Desk"
        #expect(own.isTranslocated(.init(executable: moved, size: 4096)))
        // Another build of the app, another app, or a copy in an ordinary folder.
        #expect(!own.isTranslocated(.init(executable: moved, size: 5000)))
        #expect(!own.isTranslocated(.init(executable: moved.replacingOccurrences(of: "Desk.app", with: "Desk 2.app"), size: 4096)))
        #expect(!own.isTranslocated(.init(executable: "/Users/me/Build/Desk.app/Contents/MacOS/Desk", size: 4096)))
        #expect(!LiveSocket.Copy(executable: "/x/Desk", size: -1).isTranslocated(.init(executable: moved, size: -1)))
    }
}
#endif
