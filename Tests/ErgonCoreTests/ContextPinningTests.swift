import ErgonMCP
import Foundation
import Testing

/// A stand-in for an editor: one front document with text and a selection.
@MainActor
final class FakeEditor {
    var token: ErgonContextToken? = ErgonContextToken(
        object: "view", document: "doc", window: "w1", version: ErgonContextToken.version(ofText: "a\na\nb"),
        selection: [.init(location: 0, length: 3)])
    var writes = 0
    var asked = 0
    /// What happens in the app while the approval prompt is up.
    var whileAsking: @MainActor (FakeEditor) -> Void = { _ in }
    /// What happens after the last check, inside the handler, before it writes.
    var beforeWrite: @MainActor (FakeEditor) -> Void = { _ in }
}

@MainActor
struct ContextPinningTests {
    let editor = FakeEditor()

    /// `verifying: false` is a hand-written handler that forgot `ErgonPinnedContext.verify()`.
    func server(approve: Bool = true, verifying: Bool = true) throws -> MCPServer {
        let editor = editor
        let tool = DynamicTool.approvalRequired(
            "dedupe", description: "Delete duplicate lines in the selection", inputs: [],
            preview: { _ in ActionPreview(title: "dedupe", detail: "") },
            run: { @MainActor _ -> String in
                editor.beforeWrite(editor)
                if verifying { try ErgonPinnedContext.verify() }
                editor.writes += 1
                return "done"
            }
        ).pinned { editor.token }
        return try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["dedupe"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-context-\(UUID()).jsonl")
        ) { _ in
            editor.asked += 1
            editor.whileAsking(editor)
            return approve
        }
    }

    func call(_ server: MCPServer) async -> (text: String, isError: Bool, code: String?) {
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let line = await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"dedupe","arguments":{}}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)),
            case .object(let result)? = response["result"], case .array(let content)? = result["content"],
            case .object(let first)? = content.first, let text = first["text"]?.stringValue
        else { return ("", true, nil) }
        var code: String?
        if case .object(let meta)? = result["_meta"], case .object(let error)? = meta["dev.ergon/error"] { code = error["code"]?.stringValue }
        return (text, result["isError"] == .bool(true), code)
    }

    @Test func anUnchangedContextRunsTheWrite() async throws {
        let result = await call(try server())
        #expect(result.text == "done" && !result.isError)
        #expect(editor.writes == 1 && editor.asked == 1)
    }

    @Test func aSelectionMovedAfterTheRequestWasShownWritesNothing() async throws {
        editor.whileAsking = { $0.token?.selection = [.init(location: 2, length: 3)] }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed" && result.text.contains("selection"))
        #expect(editor.writes == 0 && editor.asked == 1)
    }

    @Test func aHandlerThatNeverVerifiesIsStillRefused() async throws {
        editor.whileAsking = { $0.token?.selection = [] }
        let result = await call(try server(verifying: false))
        #expect(result.code == "context_changed" && editor.writes == 0)
    }

    @Test func anEditAfterTheRequestWasShownWritesNothing() async throws {
        editor.whileAsking = { $0.token?.version = ErgonContextToken.version(ofText: "a\na\nb!") }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed" && result.text.contains("edited"))
        #expect(editor.writes == 0)
    }

    @Test func aClosedDocumentWritesNothing() async throws {
        editor.whileAsking = { $0.token = nil }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed" && result.text.contains("closed"))
        #expect(editor.writes == 0)
    }

    @Test func anotherDocumentInFrontWritesNothing() async throws {
        editor.whileAsking = { $0.token?.document = "other" }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed" && result.text.contains("Another document"))
        #expect(editor.writes == 0)
    }

    @Test func anotherWindowInFrontWritesNothing() async throws {
        editor.whileAsking = { $0.token?.window = "w2" }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed" && result.text.contains("Another window"))
        #expect(editor.writes == 0)
    }

    /// The last check sits in the handler, with no suspension point before the write.
    @Test func aChangeAfterTheLastRuntimeCheckStillWritesNothing() async throws {
        editor.beforeWrite = { $0.token?.selection = [] }
        let result = await call(try server())
        #expect(result.isError && result.code == "context_changed")
        #expect(editor.writes == 0 && editor.asked == 1)
    }

    @Test func withNothingToActOnTheUserIsNeverAsked() async throws {
        editor.token = nil
        let result = await call(try server())
        #expect(result.isError && result.text.contains("none"))
        #expect(editor.asked == 0 && editor.writes == 0)
    }

    @Test func aDeniedWriteDoesNotPoisonTheNextOne() async throws {
        let denied = await call(try server(approve: false))
        #expect(denied.isError && editor.writes == 0)
        editor.token?.selection = [.init(location: 1, length: 1)]
        let result = await call(try server())
        #expect(result.text == "done" && editor.writes == 1)
    }

    @Test func aRefusedWriteCanBeAskedAgainInTheNewContext() async throws {
        let server = try server()
        editor.whileAsking = { $0.token?.selection = [.init(location: 2, length: 1)] }
        #expect(await call(server).isError)
        editor.whileAsking = { _ in }
        let line = await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"dedupe","arguments":{}}}"#)
        #expect(line?.contains("done") == true)
        #expect(editor.writes == 1)
    }

    /// Without the scope the second call would be a duplicate of the first: same tool, same arguments.
    @Test func theSameCallOnAnotherSelectionIsANewWrite() async throws {
        let server = try server()
        #expect(await call(server).text == "done")
        editor.token?.selection = [.init(location: 4, length: 1)]
        let line = await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"dedupe","arguments":{}}}"#)
        #expect(line?.contains("done") == true)
        #expect(editor.writes == 2 && editor.asked == 2)
    }

    /// After Edit > Undo the text and selection are what they were, and the user may ask again.
    @Test func theSameCallAfterAnUndoIsANewWrite() async throws {
        let server = try server()
        #expect(await call(server).text == "done")
        let line = await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"dedupe","arguments":{}}}"#)
        #expect(line?.contains("done") == true)
        #expect(editor.writes == 2 && editor.asked == 2)
    }

    @Test func tokensDifferInEveryFieldAndNameTheCause() {
        let base = ErgonContextToken(object: "o", document: "d", window: "w", version: "1", selection: [.init(location: 0, length: 1)])
        #expect(ErgonContextChanged.between(base, and: base) == nil)
        #expect(ErgonContextChanged.between(base, and: nil)?.cause == .closed)
        var other = base
        other.object = "p"
        #expect(ErgonContextChanged.between(base, and: other)?.cause == .object)
        other.document = "e"
        #expect(ErgonContextChanged.between(base, and: other)?.cause == .document)
        other = base
        other.window = nil
        #expect(ErgonContextChanged.between(base, and: other)?.cause == .window)
        other = base
        other.version = "2"
        #expect(ErgonContextChanged.between(base, and: other)?.cause == .content)
        #expect(other.digest != base.digest)
        other = base
        other.selection = [.init(location: 0, length: 1), .init(location: 3, length: 0)]
        #expect(ErgonContextChanged.between(base, and: other)?.cause == .selection)
        #expect(other.digest != base.digest)
        #expect(ErgonContextChanged.code == "context_changed")
    }

    @Test func aReadIsNotPinned() async throws {
        let tool = DynamicTool.read("peek", description: "p", inputs: []) { _ in "x" }.pinned { nil }
        let server = try MCPServer(
            actions: [tool], exposing: ["peek"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-context-\(UUID()).jsonl"))
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let line = await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"peek","arguments":{}}}"#)
        #expect(line?.contains("\"x\"") == true)
    }
}
