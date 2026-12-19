#if canImport(AppKit)
import AppKit
import ErgonMCP
import Foundation
import Testing

// Two documents: a write bound to "the current one" lands on the one the user was asked about.

private final class Sheet {
    var lines: [String] = []
}

@MainActor
struct ContextReceiverPinTests {
    /// What is in front. Tests move it the way a click on another window would.
    private final class Front: @unchecked Sendable {
        var sheet: Sheet?
    }

    private func server(_ front: Front, whileAsking: @escaping @MainActor () -> Void = {}) throws -> MCPServer {
        let tool = DynamicTool.approvalRequired(
            "addLine", description: "Add a line to the front sheet", inputs: [],
            preview: { _ in ActionPreview(title: "Add", detail: "") },
            run: { @MainActor _ -> String in
                guard let sheet = front.sheet else { throw InputRejected("none") }
                try ErgonPinnedContext.verify()
                sheet.lines.append("added")
                return "added"
            }
        ).pinnedToReceiver { front.sheet }
        return try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["addLine"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-receiver-\(UUID()).jsonl")
        ) { _ in
            whileAsking()
            return true
        }
    }

    private func call(_ server: MCPServer, id: Int = 2) async throws -> String {
        if id == 2 {
            _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
            _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        }
        return try #require(await server.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"addLine","arguments":{}}}"#))
    }

    @Test func anotherObjectInFrontAtApprovalIsRefusedAndNeitherChanges() async throws {
        let (first, second) = (Sheet(), Sheet())
        let front = Front()
        front.sheet = first
        let line = try await call(try server(front) { front.sheet = second })
        #expect(line.contains("context_changed"))
        #expect(first.lines.isEmpty && second.lines.isEmpty)
    }

    @Test func lookingAwayAndComingBackStillRunsOnTheApprovedObject() async throws {
        let (first, second) = (Sheet(), Sheet())
        let front = Front()
        front.sheet = first
        let line = try await call(try server(front) {
            front.sheet = second
            front.sheet = first
        })
        #expect(!line.contains("context_changed"))
        #expect(first.lines == ["added"] && second.lines.isEmpty)
    }

    @Test func aNewObjectWhereAClosedOneWasIsNotTheSameObject() async throws {
        // Close a document, open another: the allocator often hands out the same address. The
        // same write on the new one within ten minutes must not be refused as a duplicate.
        let front = Front()
        let server = try server(front)
        // How many rounds it takes until an address comes back depends on what else is
        // allocating. The write limit would refuse the sixth, and has its own tests.
        server.limits.writes = nil
        var addresses: Set<ObjectIdentifier> = []
        var reused = false
        var kept: [Sheet] = []
        for round in 0..<200 where !reused {
            let sheet = Sheet()
            // The first rounds keep their objects, so the run always goes past the write limit
            // before an address can come back, however quiet the machine is.
            if round < 12 { kept.append(sheet) }
            reused = !addresses.insert(ObjectIdentifier(sheet)).inserted
            front.sheet = sheet
            let line = try await call(server, id: round + 2)
            #expect(sheet.lines == ["added"], "round \(round): \(line)")
            front.sheet = nil
        }
        withExtendedLifetime(kept) {}
        #expect(reused, "no address was reused in 200 rounds, so this run proved nothing")
    }

    @Test func anEditInTheSameObjectDoesNotRefuseAReceiverPin() async throws {
        let first = Sheet()
        let front = Front()
        front.sheet = first
        _ = try await call(try server(front) { first.lines.append("typed while asking") })
        #expect(first.lines == ["typed while asking", "added"])
    }

    @Test func theObjectGoneAtApprovalIsRefused() async throws {
        let front = Front()
        front.sheet = Sheet()
        #expect(try await call(try server(front) { front.sheet = nil }).contains("context_changed"))
    }

    @Test func theSameCallIsADuplicateOnTheSameObjectAndNewOnAnother() async throws {
        let (first, second) = (Sheet(), Sheet())
        let front = Front()
        front.sheet = first
        let server = try server(front)
        _ = try await call(server)
        #expect(try await call(server, id: 3).contains("duplicate"))
        front.sheet = second
        #expect(!(try await call(server, id: 4)).contains("duplicate"))
        #expect(first.lines == ["added"] && second.lines == ["added"])
    }

    @Test func aValueReceiverIsTheSameOneOnEveryLookup() {
        struct Settings { var size = 12 }
        #expect(ErgonContextToken.receiver(Settings()) == ErgonContextToken.receiver(Settings(size: 14)))
        let (first, second) = (Sheet(), Sheet())
        #expect(ErgonContextToken.receiver(first) != ErgonContextToken.receiver(second))
        #expect(ErgonContextToken.receiver(first) == ErgonContextToken.receiver(first))
        #expect(ErgonContextToken.receiver(nil) == nil)
    }

    // MARK: Changing text from code

    /// The window owns the undo manager, so it is returned to be kept.
    private func editor(_ text: String) -> (NSTextView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let editor = NSTextView(frame: window.contentLayoutRect)
        editor.allowsUndo = true
        editor.string = text
        window.contentView = editor
        return (editor, window)
    }

    @Test func aReplaceIsUndoableAndIsNotRewrittenBySubstitutions() async throws {
        let (editor, window) = editor("note")
        defer { withExtendedLifetime(window) {} }
        // The user's own settings may have these off. Typing "--" with them on becomes a dash.
        editor.isAutomaticDashSubstitutionEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = true
        #expect(ErgonLiveObject.replace(NSRange(location: 4, length: 0), in: editor, with: "\n-- \"signed\"", actionName: "Sign"))
        try await Task.sleep(for: .milliseconds(400))
        #expect(editor.string == "note\n-- \"signed\"")
        #expect(editor.undoManager?.undoActionName == "Sign")
        editor.undoManager?.undo()
        #expect(editor.string == "note")
    }

    @Test func aReplaceOnAReadOnlyViewChangesNothing() {
        let (editor, window) = editor("note")
        defer { withExtendedLifetime(window) {} }
        editor.isEditable = false
        #expect(!ErgonLiveObject.replace(NSRange(location: 0, length: 4), in: editor, with: "x"))
        #expect(editor.string == "note")
    }
}
#endif
