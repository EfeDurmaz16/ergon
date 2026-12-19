//
//  DemoHooks.swift
//
//  Ergon live demo for CotEditor. Not part of upstream CotEditor.
//  Test hooks only: nothing here is part of the binding. Debug builds only.
//

import AppKit
import OSLog

#if DEBUG
/// Test hooks for unattended runs when no one can click. Debug builds only, and only with
/// ERGON_DEMO_HOOKS=1 in the app's environment. Each hook does what a person would do in the
/// app: select text, press a button in the approval sheet, choose Edit > Undo or File > New.
/// `dump` only reads the text. None of them can reach the approval except by pressing the
/// sheet's own button.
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
            ("dev.ergon.demo.sheet", { _ in dumpSheet() }),
            ("dev.ergon.demo.newdoc", { _ in newDocument() }),
            ("dev.ergon.demo.editable", editable),
        ]
        for (name, hook) in hooks {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { notification in
                let argument = notification.object as? String ?? ""
                MainActor.assumeIsolated { hook(argument) }
            }
        }
        // ERGON_DEMO_HIDDEN=1 keeps an unattended run off the screen: no Dock icon, and every
        // window, the approval sheet too, is fully transparent. The hooks still press its buttons.
        if ProcessInfo.processInfo.environment["ERGON_DEMO_HIDDEN"] == "1" {
            NSApp.setActivationPolicy(.accessory)
            NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { notification in
                nonisolated(unsafe) let window = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    window?.alphaValue = 0
                    window?.ignoresMouseEvents = true
                }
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
        // A drag over the text also puts the keyboard in it, which is where menu commands go.
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: parts[0], length: parts[1]))
        self.log.notice("selected \(argument, privacy: .public)")
    }
    
    
    /// Press the button titled `argument` in the sheet on the front document window.
    private static func press(_ argument: String) {
        
        // The approval is a sheet on the window that was key when it was asked for.
        let sheets = NSApp.windows.compactMap(\.attachedSheet)
        guard let button = sheets.flatMap({ buttons(in: $0.contentView) }).first(where: { $0.title == argument })
        else { return self.log.notice("no sheet button \(argument, privacy: .public)") }
        self.log.notice("pressing \(argument, privacy: .public)")
        button.performClick(nil)
    }
    
    
    /// "0" makes the front document read-only, as a locked file is. "1" makes it editable again.
    /// CotEditor grays out its text commands in the menu while a document cannot be edited.
    private static func editable(_ argument: String) {
        
        self.textView?.isEditable = argument != "0"
        self.log.notice("editable \(argument, privacy: .public)")
    }
    
    
    /// Edit > Undo on the front document.
    private static func undo() {
        
        guard let undoManager = self.textView?.undoManager else { return }
        self.log.notice("\(undoManager.undoMenuItemTitle, privacy: .public)")
        // What the Edit menu says, for the driver to check the step has a readable name.
        try? undoManager.undoMenuItemTitle.write(toFile: NSTemporaryDirectory() + "ergon-undo.txt", atomically: true, encoding: .utf8)
        undoManager.undo()
    }
    
    
    /// File > New, which puts another document and window in front.
    private static func newDocument() {
        
        let before = NSDocumentController.shared.documents
        NSDocumentController.shared.newDocument(nil)
        self.log.notice("new document")
        // In an app that is not active a new window opens behind the others. A person who chooses
        // File > New has the app in front, and there the new window is in front. The window is
        // made a moment after the document.
        Task { @MainActor in
            for _ in 0..<40 {
                let fresh = NSDocumentController.shared.documents.first { document in !before.contains { $0 === document } }
                if let window = fresh?.windowControllers.first?.window {
                    window.orderFrontRegardless()
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    
    
    /// Write the front document's text to <container tmp>/ergon-dump.txt, for checking without a screenshot.
    private static func dump() {
        
        guard let textView else { return }
        try? textView.string.write(toFile: NSTemporaryDirectory() + "ergon-dump.txt", atomically: true, encoding: .utf8)
    }
    
    
    /// Write the text the approval sheet shows to <container tmp>/ergon-sheet.txt.
    private static func dumpSheet() {
        
        let sheets = NSApp.windows.compactMap(\.attachedSheet)
        let texts = sheets.flatMap { self.textViews(in: $0.contentView) }.filter { $0.accessibilityIdentifier() == "ergon.preview" }
        try? (texts.first?.string ?? "").write(toFile: NSTemporaryDirectory() + "ergon-sheet.txt", atomically: true, encoding: .utf8)
    }
    
    
    private static func textViews(in view: NSView?) -> [NSTextView] {
        
        guard let view else { return [] }
        if let text = view as? NSTextView { return [text] }
        return view.subviews.flatMap { self.textViews(in: $0) }
    }
    
    
    private static func buttons(in view: NSView?) -> [NSButton] {
        
        guard let view else { return [] }
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap { buttons(in: $0) }
    }
}
#endif
