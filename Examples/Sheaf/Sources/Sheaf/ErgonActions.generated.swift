// ergon:generated sha256:0f3af7ef51149c6f9f6aa1d63fcee594e62d188f0e9ccd8fc8e92a9429624287. Do not edit; run `ergon generate`.
import ErgonMCP
import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Actions selected in ergon.json, exposed by `Sheaf mcp`.
enum ErgonActions {
    static var all: [DynamicTool] {
        var tools: [DynamicTool] = []
        tools.append(
            DynamicTool.approvalRequired(
                "removeDuplicateLines", description: "Remove repeated lines from the selected lines of the front document. The first of each stays.",
                inputs: [],
                preview: { inputs in
                    let plain = ActionPreview(title: "removeDuplicateLines", detail: inputs.arguments.jsonString)
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread else { return plain }
                    return MainActor.assumeIsolated {
                        guard let receiver = try? ErgonActions.currentSheafTextView() else { return plain }
                        return ActionPreview.changes("removeDuplicateLines", in: receiver) {
                            receiver.removeDuplicateLines(nil)
                        }
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let receiver = try ErgonActions.currentSheafTextView()
                    try ErgonPinnedContext.verify()
                    receiver.removeDuplicateLines(nil)
                    return "removeDuplicateLines completed."
                }
            )
            .registersUndo(as: "Remove Duplicate Lines") { try ErgonActions.currentSheafTextView() }
            .pinned { ErgonContextToken.selection(of: try ErgonActions.currentSheafTextView()) }
            .enabledLikeItsMenuItem("removeDuplicateLines:", title: "Remove Duplicate Lines") { try ErgonActions.currentSheafTextView() }
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.read(
                "selectedText", description: "The text selected in the front document. Empty when nothing is selected.",
                inputs: [],
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let receiver = try ErgonActions.currentSheafTextView()
                    return receiver.selectedText
                }
            )
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.approvalRequired(
                "sortSelectedLines", description: "Sort the selected lines of the front document from A to Z.",
                inputs: [],
                preview: { inputs in
                    let plain = ActionPreview(title: "sortSelectedLines", detail: inputs.arguments.jsonString)
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread else { return plain }
                    return MainActor.assumeIsolated {
                        guard let receiver = try? ErgonActions.currentSheafTextView() else { return plain }
                        return ActionPreview.changes("sortSelectedLines", in: receiver) {
                            receiver.sortSelectedLines(nil)
                        }
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let receiver = try ErgonActions.currentSheafTextView()
                    try ErgonPinnedContext.verify()
                    receiver.sortSelectedLines(nil)
                    return "sortSelectedLines completed."
                }
            )
            .registersUndo(as: "Sort Selected Lines") { try ErgonActions.currentSheafTextView() }
            .pinned { ErgonContextToken.selection(of: try ErgonActions.currentSheafTextView()) }
            .enabledLikeItsMenuItem("sortSelectedLines:", title: "Sort Selected Lines") { try ErgonActions.currentSheafTextView() }
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.approvalRequired(
                "uppercaseSelection", description: "Make the selected text of the front document uppercase.",
                inputs: [],
                preview: { inputs in
                    let plain = ActionPreview(title: "uppercaseSelection", detail: inputs.arguments.jsonString)
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread else { return plain }
                    return MainActor.assumeIsolated {
                        guard let receiver = try? ErgonActions.currentSheafTextView() else { return plain }
                        return ActionPreview.changes("uppercaseSelection", in: receiver) {
                            receiver.uppercaseSelection(nil)
                        }
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let receiver = try ErgonActions.currentSheafTextView()
                    try ErgonPinnedContext.verify()
                    receiver.uppercaseSelection(nil)
                    return "uppercaseSelection completed."
                }
            )
            .registersUndo(as: "Uppercase Selection") { try ErgonActions.currentSheafTextView() }
            .pinned { ErgonContextToken.selection(of: try ErgonActions.currentSheafTextView()) }
            .enabledLikeItsMenuItem("uppercaseSelection:", title: "Uppercase Selection") { try ErgonActions.currentSheafTextView() }
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.read(
                "wordCount", description: "The number of words in the front document.",
                inputs: [],
                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
                    let receiver = try ErgonActions.currentSheafDocument()
                    return receiver.wordCount
                }
            )
            .runningAppOnly()
        )
        return tools
    }

    static let reads: Set<String> = ["selectedText", "wordCount"]
    static let writes: Set<String> = ["removeDuplicateLines", "sortSelectedLines", "uppercaseSelection"]

    /// Runs `ErgonSetup.setUp()` when the app conforms `ErgonActions` to it, once, before the first request.
    @MainActor static func prepare() async throws {
        if let setup = (ErgonActions.self as Any) as? ErgonSetup.Type { try await setup.setUp() }
    }

    /// The SheafDocument the user is working in, found again on every call: the front one, or the one
    /// with focus in the front window. Throws when there is none.
    @MainActor static func currentSheafDocument() throws -> SheafDocument {
        guard let object = ErgonLiveObject.current(SheafDocument.self) else { throw InputRejected("No document is open in Sheaf. Open one first.") }
        return object
    }

    /// The SheafTextView the user is working in, found again on every call: the front one, or the one
    /// with focus in the front window. Throws when there is none.
    @MainActor static func currentSheafTextView() throws -> SheafTextView {
        guard let object = ErgonLiveObject.current(SheafTextView.self) else { throw InputRejected("No document is open in Sheaf. Open one first.") }
        return object
    }

    /// The live server, kept while the app runs.
    @MainActor private static var live: LiveSocketServer?

    /// Serves these tools to `Sheaf mcp` from the running app once it has finished launching. Each
    /// write waits for Approve or Deny in a sheet on the app's front window. Call it before the app starts.
    /// Not main actor isolated, so top-level code in main.swift can call it in Swift 5 mode too.
    static func serveLiveAfterLaunch() {
        #if canImport(AppKit)
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { startLive() }
        }
        #endif
    }

    #if canImport(AppKit)
    @MainActor private static func startLive() {
        guard live == nil else { return }
        do {
            live = try MCPServer.serveOverSocket(
                name: "Sheaf", actions: all, reads: reads, writes: writes,
                confirmWrite: { await WriteAlert.confirm($0, attachedTo: NSApp.keyWindow) })
        } catch {
            FileHandle.standardError.write(Data("ergon: the Sheaf live server did not start. \(error)\n".utf8))
        }
    }
    #endif
}

/// Optional app setup for `Sheaf mcp`, such as loading a store the actions read. Conform in your own file:
///
///     extension ErgonActions: ErgonSetup {
///         static func setUp() async throws { try await Store.shared.load() }
///     }
///
/// If it throws, the server exits with the error on stderr before answering anything.
protocol ErgonSetup {
    @MainActor static func setUp() async throws
}
