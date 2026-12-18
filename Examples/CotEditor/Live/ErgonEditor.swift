//
//  ErgonEditor.swift
//
//  Ergon live demo for CotEditor. Not part of upstream CotEditor.
//
//  Two tools on the frontmost document: a read that describes the current selection, and a write
//  that runs CotEditor's own Delete Duplicate Lines on it. The write runs only after a click on
//  Approve in this app, and it goes through EditorTextView, so Edit > Undo reverts it.
//

import AppKit
import CryptoKit
import ErgonBridge
import OSLog
import TextEditing

@MainActor enum ErgonEditor {

    static let name = "CotEditor"
    static let reads: Set<String> = ["selectionInfo"]
    static let writes: Set<String> = ["deleteDuplicateLines"]

    private static let log = Logger(subsystem: "dev.ergon.demo", category: "live")
    private static var live: LiveSocketServer?
    /// Bumped on every character edit in a document, so a token never outlives an edit, an undo included.
    private static var revision = 0
    private static var observer: (any NSObjectProtocol)?


    enum Refusal: Error, CustomStringConvertible {

        case noDocument
        case emptySelection
        case multipleSelections
        case stale

        var description: String {

            switch self {
                case .noDocument: "No document is open in CotEditor."
                case .emptySelection: "The selection is empty. Select the lines to process first. CotEditor would otherwise process the whole document."
                case .multipleSelections: "Select a single range."
                case .stale: "The selection or text changed since selectionInfo. Call selectionInfo again."
            }
        }
    }


    /// The frontmost document, its focused editor and the selection, frozen at one moment.
    @MainActor struct Snapshot {

        let document: NSDocument
        let textView: EditorTextView
        let range: NSRange
        let token: String

        var string: String { self.textView.string }
        var window: NSWindow? { self.textView.window }

        /// The full lines the selection touches.
        var lineRange: NSRange { (self.string as NSString).lineRange(for: self.range) }
    }


    // MARK: Tools

    static var tools: [DynamicTool] {

        let info = DynamicTool(
            name: "selectionInfo",
            description: "Describe the selection in the frontmost CotEditor document: line count, duplicate line count and a token. Pass the token to deleteDuplicateLines.",
            arguments: [],
            effect: .read,
            run: { _ in await MainActor.run { selectionInfo() } })

        let delete = DynamicTool(
            name: "deleteDuplicateLines",
            description: "Ask the user to delete duplicate lines in the current non-empty selection of the frontmost CotEditor document. CotEditor shows the lines before and after and runs it only if the user clicks Approve. Requires the token from selectionInfo.",
            arguments: [SchemaProperty(name: "token", description: "The token selectionInfo returned for this selection", schema: .string(oneOf: []))],
            effect: .irreversible,
            preview: { arguments in
                MainActor.assumeIsolated { preview(token: arguments.string("token") ?? "") }
            },
            run: { arguments in
                try await MainActor.run { try deleteDuplicateLines(token: arguments.string("token") ?? "") }
            })

        return [info, delete]
    }


    // MARK: Lifecycle

    /// Serve the tools to this app's own `mcp` relay. Call once the app has launched.
    static func start() {

        guard self.live == nil else { return }

        self.observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: .main) { notification in
            guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let edited = ObjectIdentifier(storage)
            MainActor.assumeIsolated {
                // Only document text counts. The approval sheet's own preview is a text view too.
                guard NSApp.orderedDocuments.contains(where: { ($0 as? TextDocument).map { ObjectIdentifier($0.textStorage) == edited } ?? false }) else { return }
                ErgonEditor.revision += 1
            }
        }

        #if DEBUG
        DemoHooks.install()
        #endif
        
        do {
            self.live = try MCPServer.serveOverSocket(name: self.name, actions: self.tools, reads: self.reads, writes: self.writes, receiptContent: .digests, confirmWrite: confirm)
            self.log.notice("Ergon live socket at \(self.live?.path ?? "", privacy: .public)")
        } catch {
            self.log.error("Ergon live socket failed: \(String(describing: error), privacy: .public)")
        }
    }


    // MARK: Private Methods

    private static func snapshot() throws(Refusal) -> Snapshot {

        guard
            let document = NSApp.orderedDocuments.first,
            let textView = (document as? TextDocument)?.textView as? EditorTextView
        else { throw .noDocument }

        let ranges = textView.selectedRanges.map(\.rangeValue)
        guard ranges.count == 1, let range = ranges.first else { throw .multipleSelections }
        guard range.length > 0 else { throw .emptySelection }

        var hasher = SHA256()
        hasher.update(data: Data("\(ObjectIdentifier(document).hashValue):\(self.revision):\(range.location):\(range.length):".utf8))
        hasher.update(data: Data(textView.string.utf8))
        let token = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()

        return Snapshot(document: document, textView: textView, range: range, token: token)
    }


    private static func current(_ token: String) throws(Refusal) -> Snapshot {

        let snapshot = try self.snapshot()
        guard snapshot.token == token else { throw .stale }
        return snapshot
    }


    private static func lines(_ string: String) -> [String] {

        var lines: [String] = []
        string.enumerateLines { line, _ in lines.append(line) }
        return lines
    }


    /// The selected lines before and after CotEditor's own duplicate removal, computed without editing anything.
    private static func outcome(_ snapshot: Snapshot) -> (before: String, after: String, removed: Int) {

        let lineRange = snapshot.lineRange
        let string = snapshot.string as NSString
        let before = string.substring(with: lineRange)
        guard let context = snapshot.string.deleteDuplicateLine(in: [snapshot.range]) else { return (before, before, 0) }

        let after = NSMutableString(string: before)
        for range in context.ranges.sorted(using: KeyPathComparator(\.location, order: .reverse)) {
            after.deleteCharacters(in: NSRange(location: range.location - lineRange.location, length: range.length))
        }
        return (before, after as String, context.ranges.count)
    }


    /// A refusal is an answer, not a failure, so the client learns what to fix.
    private static func selectionInfo() -> String {

        let snapshot: Snapshot
        do {
            snapshot = try self.snapshot()
        } catch {
            return JSONValue.object(["refused": .string(error.description)]).jsonString
        }
        let outcome = self.outcome(snapshot)
        let result: JSONValue = .object([
            "document": .string(snapshot.document.displayName ?? "Untitled"),
            "selectedLines": .number(Double(self.lines(outcome.before).count)),
            "duplicateLines": .number(Double(outcome.removed)),
            "token": .string(snapshot.token),
        ])
        return result.jsonString
    }


    private static func preview(token: String) -> ActionPreview {

        let snapshot: Snapshot
        do {
            snapshot = try self.current(token)
        } catch {
            return ActionPreview(title: "Delete Duplicate Lines", detail: "This request will be refused. \(error)")
        }

        let outcome = self.outcome(snapshot)
        let before = self.lines(outcome.before)
        let after = self.lines(outcome.after)
        let detail = """
            \(snapshot.document.displayName ?? "Untitled"): \(before.count) selected lines, \(outcome.removed) duplicates to delete.

            Before (\(before.count) lines):
            \(before.joined(separator: "\n"))

            After (\(after.count) lines):
            \(after.joined(separator: "\n"))
            """
        return ActionPreview(title: "Delete Duplicate Lines", detail: detail)
    }


    /// Ask in this app. Requests for a stale or empty selection are denied without asking.
    private static func confirm(_ approval: Approval) async -> Bool {

        let token = ToolArguments(jsonString: approval.argumentsJSON).string("token") ?? ""
        guard let snapshot = try? self.current(token) else { return false }

        return await WriteAlert.confirm(approval, attachedTo: snapshot.window)
    }


    private static func deleteDuplicateLines(token: String) throws -> String {

        let snapshot = try self.current(token)
        let outcome = self.outcome(snapshot)
        guard outcome.removed > 0 else { return "No duplicate lines in the selection. Nothing changed." }

        let original = snapshot.string
        // CotEditor's own action, so the edit registers as "Delete Duplicate Lines" with the document's undo manager.
        snapshot.textView.deleteDuplicateLine(nil)
        guard snapshot.textView.string != original else { throw Refusal.stale }

        return "Deleted \(outcome.removed) duplicate lines. Undo with Edit > Undo Delete Duplicate Lines."
    }
}


#if DEBUG
/// Test hooks for unattended runs when no one can click. Debug builds only, and only with
/// ERGON_DEMO_HOOKS=1 in the app's environment. Each hook does what a person would do in the
/// app: select text, press a button in the approval sheet, or choose Edit > Undo. `dump`
/// only reads the text. None of them
/// can reach the approval except by pressing the sheet's own button.
@MainActor enum DemoHooks {
    
    private static let log = Logger(subsystem: "dev.ergon.demo", category: "hooks")
    
    static func install() {
        
        guard ProcessInfo.processInfo.environment["ERGON_DEMO_HOOKS"] == "1" else { return }
        
        let center = DistributedNotificationCenter.default()
        let hooks: [(String, @MainActor (String) -> Void)] = [
            ("dev.ergon.demo.select", select),
            ("dev.ergon.demo.press", press),
            ("dev.ergon.demo.undo", { _ in undo() }),
            ("dev.ergon.demo.dump", { _ in dump() }),
        ]
        for (name, hook) in hooks {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { notification in
                let argument = notification.object as? String ?? ""
                MainActor.assumeIsolated { hook(argument) }
            }
        }
        // Loud on purpose: with these hooks any local process can press Approve.
        let warning = "ERGON_DEMO_HOOKS=1: demo hooks are installed. Any local process can now press Approve in this app. Never ship or copy this."
        self.log.fault("\(warning, privacy: .public)")
        FileHandle.standardError.write(Data(("warning: " + warning + "\n").utf8))
    }
    
    
    private static var textView: EditorTextView? {
        
        (NSApp.orderedDocuments.first as? TextDocument)?.textView as? EditorTextView
    }
    
    
    /// "location,length" in UTF-16 units, like a drag over the text.
    private static func select(_ argument: String) {
        
        let parts = argument.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2, let textView else { return }
        textView.setSelectedRange(NSRange(location: parts[0], length: parts[1]))
        self.log.notice("selected \(argument, privacy: .public)")
    }
    
    
    /// Press the button titled `argument` in the sheet on the front document window.
    private static func press(_ argument: String) {
        
        guard
            let sheet = self.textView?.window?.attachedSheet,
            let button = buttons(in: sheet.contentView).first(where: { $0.title == argument })
        else { return self.log.notice("no sheet button \(argument, privacy: .public)") }
        self.log.notice("pressing \(argument, privacy: .public)")
        button.performClick(nil)
    }
    
    
    /// Edit > Undo on the front document.
    private static func undo() {
        
        guard let undoManager = self.textView?.undoManager else { return }
        self.log.notice("\(undoManager.undoMenuItemTitle, privacy: .public)")
        undoManager.undo()
    }
    
    
    /// Write the front document's text to <container tmp>/ergon-dump.txt, for checking without a screenshot.
    private static func dump() {
        
        guard let textView else { return }
        try? textView.string.write(toFile: NSTemporaryDirectory() + "ergon-dump.txt", atomically: true, encoding: .utf8)
    }
    
    
    private static func buttons(in view: NSView?) -> [NSButton] {
        
        guard let view else { return [] }
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap { buttons(in: $0) }
    }
}
#endif
