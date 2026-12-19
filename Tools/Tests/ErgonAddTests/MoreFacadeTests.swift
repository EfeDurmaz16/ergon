import ErgonScan
import Foundation
import Testing
@testable import ErgonAdd

/// Command servers and self-posted notifications as facade surfaces, read from the Shapes fixtures.
@Suite("Facade surfaces: command servers and notifications")
struct MoreFacadeTests {
    static let shapes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Shapes")

    func surfaces(_ fixture: String) throws -> AppSurfaces {
        try ErgonScanner.surfaces(root: Self.shapes.appendingPathComponent(fixture).path)
    }

    func plan(_ fixture: String, _ request: FacadeRequest, existing: (path: String, text: String)? = nil) throws -> FacadePlan {
        let root = Self.shapes.appendingPathComponent(fixture).path
        return try Facade.plan(request, app: fixture, surfaces: try surfaces(fixture), report: try ErgonScanner.scan(root: root), existing: existing)
    }

    @Test func aCommandServerListsItsCommandsByTheWordsTheParserTakes() throws {
        let server = try #require(try surfaces("Paneld").surfaces.first { $0.kind == .commandServer })
        #expect(server.id == "commands:Command")
        // `workspace` and `focus` come from the parser's cases, not from the type names FocusWorkspace and FocusPane.
        #expect(server.names == ["list-panes", "focused", "workspace", "focus"])
        #expect(server.lookup == "parseCommand" && server.module == "PanelCore")
    }

    @Test func oneFunctionPerCommandAndTheHelperOnlyOnce() throws {
        let first = try plan("Paneld", FacadeRequest(name: "listPanes", over: "commands:Command", targetModule: "Paneld"))
        #expect(first.function.contains(#"try await runCommand(["list-panes"])"#))
        #expect(first.function.contains("private static func runCommand(_ words: [String]) async throws -> String"))
        #expect(first.function.contains("public static func listPanes() async throws -> String"))
        #expect(first.hasPlaceholder && first.needsApp)
        #expect(first.candidateID.hasSuffix("#PaneldAnswers.listPanes()"))

        // With the helper in the file, the next command is complete apart from its description.
        let second = try plan("Paneld", FacadeRequest(name: "focusPane", over: "commands:Command/focus", parameters: "paneId: Int", isWrite: true),
                              existing: (first.path, first.text))
        #expect(second.function.contains(#"try await runCommand(["focus", "--pane-id", String(describing: paneId)])"#))
        #expect(!second.function.contains("func runCommand"))
        #expect(second.text.components(separatedBy: "func runCommand(").count == 2)
        #expect(second.candidateID.hasSuffix("#PaneldAnswers.focusPane(paneId:)"))
    }

    @Test func theWordsACommandTakesCanBeStated() throws {
        let list = try plan("Paneld", FacadeRequest(name: "listPanes", over: "commands:Command/list-panes --json"))
        #expect(list.function.contains(#"try await runCommand(["list-panes", "--json"])"#))
        let bare = try plan("Paneld", FacadeRequest(name: "focusWorkspace", over: "commands:Command/workspace <name>", parameters: "name: String", isWrite: true))
        #expect(bare.function.contains(#"try await runCommand(["workspace", String(describing: name)])"#))
        #expect { try plan("Paneld", FacadeRequest(name: "x", over: "commands:Command/workspace <who>", parameters: "name: String", isWrite: true)) } throws: {
            "\($0)".contains("<who> in the command's words is not a parameter")
        }
        #expect { try plan("Paneld", FacadeRequest(name: "x", over: "commands:Command/focus --pane-id", parameters: "paneId: Int", isWrite: true)) } throws: {
            "\($0)".contains("Put <paneId> where")
        }
    }

    @Test func aCommandThatChangesTheAppIsRefusedAsARead() throws {
        let server = try #require(try surfaces("Paneld").surfaces.first { $0.kind == .commandServer })
        // list-panes and focused only read the tree. workspace and focus call Tree.shared.focus(...).
        #expect(server.readOnlyNames == ["list-panes", "focused"])
        #expect { try plan("Paneld", FacadeRequest(name: "focusPane", over: "commands:Command/focus", parameters: "paneId: Int")) } throws: {
            "\($0)".contains("cannot be added as a read") && "\($0)".contains("list-panes, focused")
        }
        #expect { try plan("Gauges", FacadeRequest(name: "switchModule", over: "notification:toggleModule")) } throws: {
            "\($0)".contains("cannot be added as a read")
        }
    }

    @Test func aCommandThatIsNotThereIsRefusedWithTheList() throws {
        #expect { try plan("Paneld", FacadeRequest(name: "reload", over: "commands:Command", isWrite: true)) } throws: { error in
            "\(error)".contains("--over commands:Command/<command>") && "\(error)".contains("list-panes, focused, workspace, focus")
        }
        #expect { try plan("Paneld", FacadeRequest(name: "x", over: "commands:Command/quit", isWrite: true)) } throws: { "\($0)".contains("no command named quit") }
    }

    @Test func aNotificationWithUserInfoBecomesAPostWithTypedParameters() throws {
        let toggle = try #require(try surfaces("Gauges").surfaces.first { $0.id == "notification:toggleModule" })
        #expect(toggle.names == ["module", "state"] && toggle.lookup == "String,Bool" && toggle.type == ".toggleModule")
        let plan = try plan("Gauges", FacadeRequest(name: "switchModule", over: "notification:toggleModule", isWrite: true))
        #expect(plan.function.contains("static func switchModule(module: String, state: Bool) -> String"))
        #expect(plan.function.contains(#"NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": module, "state": state])"#))
        #expect(plan.notes.contains { $0.contains("Pair it with a read") })
        #expect(plan.needsApp)
    }

    @Test func aNotificationThatCarriesAnObjectLeavesTheObjectToTheDeveloper() throws {
        let requested = try #require(try surfaces("Tiler").surfaces.first { $0.kind == .postedNotification })
        #expect(requested.id == "notification:requested" && requested.type == "Placement.requested" && requested.runner == "PlacementRequest")
        let plan = try plan("Tiler", FacadeRequest(name: "place", over: "notification:requested", parameters: "placement: String", isWrite: true))
        #expect(plan.function.contains("post(name: Placement.requested, object: <#the PlacementRequest to send#>)"))
        #expect(plan.hasPlaceholder)
    }

    @Test func eventsAndSystemNotificationsAreNotListed() {
        let source = """
        import AppKit
        extension Notification.Name {
            static let unreadCountDidChange = Notification.Name("UnreadCountDidChange")
            static let refreshAll = Notification.Name("RefreshAll")
            static let neverObserved = Notification.Name("NeverObserved")
        }
        final class Center {
            func start() {
                NotificationCenter.default.addObserver(forName: .unreadCountDidChange, object: nil, queue: .main) { _ in }
                NotificationCenter.default.addObserver(forName: .refreshAll, object: nil, queue: .main) { _ in }
                NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in }
            }
            func changed() { NotificationCenter.default.post(name: .unreadCountDidChange, object: nil) }
            func refresh() { NotificationCenter.default.post(name: .refreshAll, object: nil) }
            func other() { NotificationCenter.default.post(name: .neverObserved, object: nil) }
            // NotificationCenter.default.post(name: .commentedOut, object: nil)
        }
        """
        let found = ErgonScanner.surfaces(sources: [SourceFile(path: "Sources/App/Center.swift", text: source)])
        #expect(found.surfaces.filter { $0.kind == .postedNotification }.map(\.id) == ["notification:refreshAll"])
    }

    @Test func aProtocolWithRunButNoParserIsNotACommandServer() {
        let source = """
        protocol Job { func run() }
        struct A: Job { func run() {} }
        struct B: Job { func run() {} }
        struct C: Job { func run() {} }
        """
        let found = ErgonScanner.surfaces(sources: [SourceFile(path: "Sources/App/Jobs.swift", text: source)])
        #expect(!found.surfaces.contains { $0.kind == .commandServer })
    }
}
