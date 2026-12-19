// ergon:generated sha256:d9db7618118263ea6a2c13ab488c1d79e752ae6456b091141b0b25a11616fc7a. Do not edit; run `ergon generate`.
// swiftlint:disable all
import ErgonMCP
import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Actions selected in ergon.json, exposed by `Notebook mcp`.
enum ErgonActions {
    static var all: [DynamicTool] {
        var tools: [DynamicTool] = []
        tools.append(
            DynamicTool.approvalRequired(
                "addNote", description: "Add a note with a title and text. Returns the new note's title.",
                inputs: [
                    .input("title", String.self),
                    .input("body", String.self),
                ],
                preview: { inputs in
                    let plain = ActionPreview(title: "addNote", detail: inputs.arguments.jsonString)
                    return plain
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let title: String = try inputs.required("title")
                    let body: String = try inputs.required("body")
                    let receiver = try ErgonActions.currentNotebook()
                    try ErgonPinnedContext.verify()
                    return receiver.addNote(title: title, body: body)
                }
            )
            .registersUndo(as: "Add Note") { try ErgonActions.currentNotebook() }
            .pinnedToReceiver { try ErgonActions.currentNotebook() }
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.approvalRequired(
                "archiveSelectedNotes", description: "Archive the notes selected in the notebook window. Returns how many were archived.",
                inputs: [],
                preview: { inputs in
                    let plain = ActionPreview(title: "archiveSelectedNotes", detail: inputs.arguments.jsonString)
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread else { return plain }
                    return MainActor.assumeIsolated {
                        guard let receiver = try? ErgonActions.currentNotebook() else { return plain }
                        if let custom = (ErgonActions.self as Any) as? ErgonPreviewArchiveSelectedNotes.Type {
                            let make = { () throws -> ActionPreview in
                                return custom.previewArchiveSelectedNotes(receiver: receiver)
                            }
                            if let made = try? make() { return made }
                        }
                        return ActionPreview.selection("archiveSelectedNotes", of: receiver)
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
                    let receiver = try ErgonActions.currentNotebook()
                    try ErgonPinnedContext.verify()
                    return receiver.archiveSelectedNotes()
                }
            )
            .registersUndo(as: "Archive Selected Notes") { try ErgonActions.currentNotebook() }
            .pinned { ErgonContextToken.selection(of: try ErgonActions.currentNotebook()) }
            .hook(.preview, "ErgonPreviewArchiveSelectedNotes", found: (ErgonActions.self as Any) is ErgonPreviewArchiveSelectedNotes.Type)
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.approvalRequired(
                "deleteArchivedNotes", description: "Delete every archived note for good. Returns how many were deleted.",
                inputs: [],
                preview: { inputs in
                    let plain = ActionPreview(title: "deleteArchivedNotes", detail: inputs.arguments.jsonString)
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread else { return plain }
                    return MainActor.assumeIsolated {
                        guard let receiver = try? ErgonActions.currentNotebook() else { return plain }
                        if let custom = (ErgonActions.self as Any) as? ErgonPreviewDeleteArchivedNotes.Type {
                            let make = { () throws -> ActionPreview in
                                return custom.previewDeleteArchivedNotes(receiver: receiver)
                            }
                            if let made = try? make() { return made }
                        }
                        return ActionPreview.selection("deleteArchivedNotes", of: receiver)
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
                    let receiver = try ErgonActions.currentNotebook()
                    try ErgonPinnedContext.verify()
                    return receiver.deleteArchivedNotes()
                }
            )
            .registersUndo(as: "Delete Archived Notes") { try ErgonActions.currentNotebook() }
            .pinned { ErgonContextToken.selection(of: try ErgonActions.currentNotebook()) }
            .hook(.preview, "ErgonPreviewDeleteArchivedNotes", found: (ErgonActions.self as Any) is ErgonPreviewDeleteArchivedNotes.Type)
            .runningAppOnly()
            .requiringDeviceOwner()
        )
        tools.append(
            DynamicTool.read(
                "noteTitles", description: "The titles of the notes in the notebook, without archived ones.",
                inputs: [
                    .input("limit", Int.self, description: "limit: most items to return, 50 unless given", optional: true, limits: InputLimits(minimum: 1, maximum: 200)),
                    .input("offset", Int.self, description: "offset: items to skip, to get the next page", optional: true, limits: InputLimits(minimum: 0)),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> [String] in
                    let pageLimit: Int? = try inputs.optional("limit")
                    let pageOffset: Int? = try inputs.optional("offset")
                    let receiver = try ErgonActions.currentNotebook()
                    return ResultPage.page(receiver.noteTitles, limit: pageLimit, offset: pageOffset)
                }
            )
            .runningAppOnly()
        )
        tools.append(
            DynamicTool.read(
                "search", description: "The titles of the notes whose title or text contains the given words.",
                inputs: [
                    .input("text", String.self, description: "text: search for text."),
                    .input("limit", Int.self, description: "limit: most items to return, 50 unless given", optional: true, limits: InputLimits(minimum: 1, maximum: 200)),
                    .input("offset", Int.self, description: "offset: items to skip, to get the next page", optional: true, limits: InputLimits(minimum: 0)),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> [String] in
                    let text: String = try inputs.required("text")
                    let pageLimit: Int? = try inputs.optional("limit")
                    let pageOffset: Int? = try inputs.optional("offset")
                    let receiver = try ErgonActions.currentNotebook()
                    return ResultPage.page(receiver.search(for: text), limit: pageLimit, offset: pageOffset)
                }
            )
            .runningAppOnly()
        )
        return tools
    }

    static let reads: Set<String> = ["noteTitles", "search"]
    static let writes: Set<String> = ["addNote", "archiveSelectedNotes", "deleteArchivedNotes"]

    /// Runs `ErgonSetup.setUp()` when the app conforms `ErgonActions` to it, once, before the first request.
    @MainActor static func prepare() async throws {
        if let setup = (ErgonActions.self as Any) as? ErgonSetup.Type { try await setup.setUp() }
    }

    /// Whether AI access to Notebook is paused. While it is, every tool call from every client fails
    /// with `paused` and nothing runs. The pause holds across launches until it is taken back.
    static var isAIPaused: Bool { AIPause.isPaused(app: "Notebook") }

    /// Pauses or resumes AI access to Notebook. Wire it to a menu item or a button in your app.
    static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: "Notebook") }

    /// The Notebook of the window the user is working in, found again on every call. A window
    /// says which one it shows with `.ergonLive(model)` on its SwiftUI view, or with
    /// `ErgonLiveObject.attach(model, to: window)`. Throws when no window shows one.
    @MainActor static func currentNotebook() throws -> Notebook {
        guard let object = ErgonLiveObject.current(Notebook.self) else { throw InputRejected("Notebook has no open window that shows a Notebook. Open one first.") }
        return object
    }

    /// The live server, kept while the app runs.
    @MainActor private static var live: LiveSocketServer?

    /// Serves these tools to `Notebook mcp` from the running app once it has finished launching. Each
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
    #if DEBUG
    /// For this app's own tests: answers a write in place of the approval sheet. It exists only in a
    /// debug build. A release build has no such member, and in no build can anything outside the
    /// process (an environment variable, a launch argument, a file) set it.
    @MainActor static var confirmWriteForTesting: (@MainActor @Sendable (Approval) async -> Bool)?

    /// For this app's own tests: starts the live server now instead of when the app finishes launching.
    @MainActor static func startLiveForTesting() { startLive() }
    #endif

    @MainActor private static func confirmWrite(_ approval: Approval) async -> Bool {
        #if DEBUG
        if let answer = confirmWriteForTesting { return await answer(approval) }
        #endif
        return await WriteAlert.confirm(approval, attachedTo: NSApp.keyWindow)
    }

    @MainActor private static func startLive() {
        guard live == nil else { return }
        do {
            live = try MCPServer.serveOverSocket(
                name: "Notebook", actions: all, reads: reads, writes: writes,
                confirmWrite: { await confirmWrite($0) })
        } catch {
            FileHandle.standardError.write(Data("ergon: the Notebook live server did not start. \(error)\n".utf8))
        }
    }
    #endif
}

/// Optional app setup for `Notebook mcp`, such as loading a store the actions read. Conform in your own file:
///
///     extension ErgonActions: ErgonSetup {
///         static func setUp() async throws { try await Store.shared.load() }
///     }
///
/// If it throws, the server exits with the error on stderr before answering anything.
protocol ErgonSetup {
    @MainActor static func setUp() async throws
}

/// Optional approval sheet text for `archiveSelectedNotes`. Keep it pure: it runs before the user decides.
/// Conform in your own file:
///
///     extension ErgonActions: ErgonPreviewArchiveSelectedNotes {
///         static func previewArchiveSelectedNotes(receiver: Notebook) -> ActionPreview {
///             ActionPreview(title: "...", detail: "...")
///         }
///     }
protocol ErgonPreviewArchiveSelectedNotes {
    @MainActor static func previewArchiveSelectedNotes(receiver: Notebook) -> ActionPreview
}

/// Optional approval sheet text for `deleteArchivedNotes`. Keep it pure: it runs before the user decides.
/// Conform in your own file:
///
///     extension ErgonActions: ErgonPreviewDeleteArchivedNotes {
///         static func previewDeleteArchivedNotes(receiver: Notebook) -> ActionPreview {
///             ActionPreview(title: "...", detail: "...")
///         }
///     }
protocol ErgonPreviewDeleteArchivedNotes {
    @MainActor static func previewDeleteArchivedNotes(receiver: Notebook) -> ActionPreview
}
