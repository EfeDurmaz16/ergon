import Foundation
import Testing
@testable import ErgonScan

/// Swift members a mixed AppKit app exposes to the Objective-C runtime: what binds, and the
/// reason when something does not.
@Suite("Objective-C runtime members")
struct ObjCMemberTests {
    static let source = #"""
import AppKit

/// Owns the document window.
@MainActor
final class DocumentWindowController: NSWindowController {
    @IBOutlet weak var textView: NSTextView!
    var wordLimit = 500

    /// Counts the words in the open document.
    @objc func wordCount() -> Int { textView.string.split(separator: " ").count }

    @IBAction func toggleSidebar(_ sender: Any?) { sidebarShown.toggle() }
    @IBAction func exportPDF(_ sender: NSMenuItem) { }
    @objc func setZoom(_ percent: Int) { zoom = percent }
    @objc dynamic var zoom: Int = 100
    @objc var documentTitle: String { window?.title ?? "" }
    var sidebarShown = false

    @objc private func tick(_ timer: Timer) { }
    @objc func handle(_ notification: Notification) { }
    @objc func windowDidResize(_ notification: Notification) { }
    override func windowDidLoad() { super.windowDidLoad() }
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool { true }
}

class Library: NSObject {
    @objc static let shared = Library()
    @objc func titles() -> [String] { [] }
    @objc func add(title: String, pages: Int) -> Bool { true }
    @objc(removeBookNamed:) func remove(named: String) { }
    @objc func cover(for title: String) -> NSImage? { nil }
    @objc func lookup(_ title: String, completion: @escaping (String?) -> Void) { }
}

@objcMembers class Settings: NSObject {
    var fontSize: Int = 12
    func reset() { fontSize = 12 }
    func name(for size: Int) -> String { "\(size)" }
}

@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource {
    var rows: [String] = []
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    @objc func reload() { }
    @IBAction func delete(_ sender: Any?) { }
    @objc func selectedTitle() -> String? { nil }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { }
    @IBAction func showPreferences(_ sender: Any?) { }
    @objc func openRecent(_ sender: NSMenuItem) { }
}

extension DocumentWindowController {
    @IBAction func changeScale(_ sender: NSSlider) { zoom = sender.integerValue }
    @IBAction func revert(_ sender: Any) { }
    @objc func handleReveal(_ command: NSScriptCommand) { }
    override func mouseDown(with event: NSEvent) { }
    override func close() { }
    func applicationShouldTerminate(_ sender: NSApplication) -> Bool { true }
    @objc func export(_ view: NSView) { }
}
"""#
    static let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/Mixed/Controllers.swift", text: source)])

    static func candidate(_ name: String) throws -> Candidate {
        try #require(report.candidates.first { $0.qualifiedName == name }, "\(name)")
    }

    static func codes(_ name: String) throws -> [BindingIssue.Code] { try candidate(name).binding.issues.map(\.code) }

    @Test func plainWorkBindsOnTheLiveObjectOrTheSharedOne() throws {
        for name in ["DocumentWindowController.wordCount", "DocumentWindowController.setZoom", "DocumentWindowController.documentTitle",
                     "SidebarViewController.selectedTitle", "SidebarViewController.reload"] {
            let found = try Self.candidate(name)
            #expect(found.binding.status == .bindable, "\(name)")
            #expect(found.binding.receiver.strategies == [.liveObject], "\(name)")
        }
        // An NSObject with `shared`, a custom selector name, and @objcMembers.
        #expect(try Self.candidate("Library.titles").binding.receiver.strategies.first == .sharedInstance)
        #expect(try Self.candidate("Library.remove").binding.status == .bindable)
        #expect(try Self.candidate("Settings.name").binding.status == .bindable)
        // An action with an optional sender is called without one.
        #expect(try Self.candidate("DocumentWindowController.toggleSidebar").binding.omittedParameters == ["sender"])
        // An override that is an action a person asks for stays.
        #expect(try Self.candidate("DocumentWindowController.close").binding.status == .bindable)
    }

    @Test func whatTheSystemCallsIsNotATool() throws {
        let expected: [(String, String)] = [
            ("DocumentWindowController.windowDidLoad", "the system calls this override at its own moment (`windowDidLoad`)"),
            ("DocumentWindowController.mouseDown", "the event system calls it with a `NSEvent`"),
            ("DocumentWindowController.tick", "a timer calls it with a `Timer`"),
            ("DocumentWindowController.handle", "the system calls it with a `Notification`"),
            ("DocumentWindowController.windowDidResize", "the system calls it with a `Notification`"),
            ("DocumentWindowController.validateMenuItem", "the system calls it to enable or disable a control (`validateMenuItem`)"),
            ("DocumentWindowController.handleReveal", "the AppleScript system calls it with a `NSScriptCommand`"),
            ("DocumentWindowController.applicationShouldTerminate", "a delegate or data source method: `NSApplication` calls it"),
            ("SidebarViewController.numberOfRows", "a delegate or data source method: `NSTableView` calls it"),
            ("AppDelegate.applicationDidFinishLaunching", "the system calls it with a `Notification`"),
        ]
        for (name, message) in expected {
            let found = try Self.candidate(name)
            #expect(found.binding.status == .notBindable, "\(name)")
            // One reason, and no list of type problems that would read as fixable.
            #expect(found.binding.issues.map(\.code) == [.systemCallback], "\(name)")
            #expect(found.binding.issues.first?.message == message + "; it is not something a person asks for", "\(name)")
        }
    }

    @Test func anActionThatIgnoresItsSenderGetsAWrapperToPaste() throws {
        let export = try Self.candidate("DocumentWindowController.exportPDF")
        #expect(export.binding.issues.map(\.code) == [.actionSender])
        #expect(export.binding.issues[0].message == "an action method: `sender` is the control that sent it, and the body never reads it")
        #expect(export.binding.issues[0].suggestion == """
            // In Sources/Mixed/Controllers.swift: calls the action without a control. The body never reads `sender`.
            extension DocumentWindowController {
                func ergonExportPDF() { exportPDF(NSMenuItem()) }
            }
            """)
        // `Any` cannot be made from nothing, so the controller itself stands in.
        #expect(try Self.candidate("DocumentWindowController.revert").binding.issues[0].suggestion?.contains("func ergonRevert() { revert(self) }") == true)
        #expect(try Self.candidate("AppDelegate.openRecent").binding.issues.first { $0.code == .actionSender }?.suggestion?.contains("openRecent(NSMenuItem())") == true)
    }

    @Test func anActionThatReadsItsSenderNeedsTheRealControl() throws {
        let scale = try Self.candidate("DocumentWindowController.changeScale")
        #expect(scale.binding.issues.map(\.code) == [.actionSender])
        #expect(scale.binding.issues[0].message == "an action method that reads its sender: it needs the real `NSSlider` that sent it, which a tool call does not have")
        #expect(scale.binding.issues[0].suggestion == nil)
    }

    @Test func otherFrameworkObjectsKeepTheTypeReason() throws {
        // Not an action and not a callback: a helper that takes a view.
        #expect(try Self.codes("DocumentWindowController.export") == [.unsupportedType])
        #expect(try Self.codes("Library.cover") == [.unsupportedType])
        #expect(try Self.codes("Library.lookup") == [.closureParameter])
    }

    /// The share of this fixture that binds, so a change to the rules shows up as a number.
    @Test func theShareThatBinds() {
        let summary = Self.report.summary
        #expect(summary.candidates == 31)
        // The app delegate's action needs the app's own delegate, not a new one.
        #expect(summary.bindable == 13)
        #expect(summary.byIssue["systemCallback"] == 10 && summary.byIssue["actionSender"] == 4)
    }

    @Test func objectiveCFilesAreCountedNotRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-objc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "func hello() -> String { \"hi\" }".write(to: root.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        for name in ["Legacy.m", "Bridge.mm", "Legacy.h"] {
            try "@implementation Legacy @end".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let report = try ErgonScanner.scan(root: root.path)
        let note = try #require(report.limits.first { $0.code == .objectiveCSource })
        #expect(note.count == 2)
        #expect(report.summary.candidates == 1)
    }
}
