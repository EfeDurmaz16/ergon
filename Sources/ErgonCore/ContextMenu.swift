import Foundation

#if canImport(AppKit)
import AppKit

/// The app's menu command cannot run right now. Nothing was done and nobody was asked.
public struct ErgonMenuUnavailable: ToolRefusal, Equatable, CustomStringConvertible {
    /// Why the command cannot run.
    public enum Cause: String, Sendable, Equatable {
        /// The main menu has no item at that path.
        case missing
        /// The item is a submenu or a separator, or it has no action.
        case notACommand
        /// Several menu items send the same action, and they differ only in what the action
        /// reads from the item, such as its tag.
        case ambiguous
        /// The app says the item is disabled: its target's validation returned false, or nothing
        /// in the front window handles it.
        case disabled
        /// A SwiftUI command that follows the focused window, asked for while the app is not
        /// the one in front. SwiftUI turns such a command off until the app is active again.
        case needsFocus
    }

    /// Why the command cannot run.
    public let cause: Cause
    /// The path as the user reads it, such as `Text > Sort Lines`.
    public let command: String

    /// `command_unavailable`, the code a client gets.
    public var code: String { "command_unavailable" }

    /// One sentence for the client's user.
    public var reason: String {
        switch cause {
        case .missing: "The menu has no command \(command)."
        case .notACommand: "\(command) is a menu, not a command."
        case .ambiguous: "Several menu items run \(command), so it is not clear which one is meant. Add it by its titles instead, as in `ergon add \"menu:File > Export\"`."
        case .needsFocus: "\(command) is turned off while the app is not the one in front: it follows the focused window, and a background app has none. Bring the app to the front and try again."
        case .disabled: "\(command) is disabled in the menu right now, so it was not run. It usually needs a document, a selection or another state the app is not in."
        }
    }

    public var description: String { reason }
}

/// One command of the app's main menu, found by its titles: `["Text", "Sort Lines"]`.
///
/// A mature app already has its features in the menu bar, each with a title, an action and a
/// rule for when it is enabled. A tool made from a menu command runs exactly what the menu item
/// runs, on what the menu item would run it on, and refuses when the menu item is disabled.
///
/// The target is found the way AppKit finds it, with one difference: the search starts at the
/// app's front window even when the app is not the active one. An AI client asks while the user
/// is in another app, where `NSApp.keyWindow` is nil and AppKit itself would disable every
/// command that acts on a document.
@MainActor
public struct ErgonMenuCommand {
    /// The menu item, which is also what the action gets as its sender.
    public let item: NSMenuItem
    /// What the action is sent to. Nil when nothing handles it.
    public let target: AnyObject?
    /// The window the command acts in, when it goes through a window's responder chain.
    public let window: NSWindow?
    /// What the app would show for the item right now: enabled or greyed out.
    public let isEnabled: Bool

    /// The titles joined the way the user reads them.
    public nonisolated static func name(_ path: [String]) -> String { path.joined(separator: " > ") }

    /// Finds the command and asks the app whether it is enabled, as opening the menu would.
    public static func find(_ path: [String], in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand {
        let command = name(path)
        guard var menu = mainMenu ?? NSApp?.mainMenu, !path.isEmpty else { throw ErgonMenuUnavailable(cause: .missing, command: command) }
        var found: NSMenuItem?
        for (depth, title) in path.enumerated() {
            guard let item = menu.items.first(where: { same($0.title, title) }) else {
                throw ErgonMenuUnavailable(cause: .missing, command: command)
            }
            if depth == path.count - 1 {
                found = item
            } else {
                guard let submenu = item.submenu else { throw ErgonMenuUnavailable(cause: .missing, command: command) }
                // An app that fills a menu when it opens gets the chance to.
                submenu.delegate?.menuNeedsUpdate?(submenu)
                menu = submenu
            }
        }
        // A leaf with no action is a disabled command: SwiftUI takes the action off a button
        // that is `.disabled`. `resolve` reports it as not enabled.
        guard let item = found, !item.isSeparatorItem, !item.hasSubmenu else {
            throw ErgonMenuUnavailable(cause: .notACommand, command: command)
        }
        return resolve(item, windows: windows)
    }

    /// Finds the command by the action its menu item sends, such as `sortLines:`. Titles change
    /// with the user's language; the action does not.
    ///
    /// An action no menu item sends still runs through the responder chain, and its target is
    /// asked with a stand-in item that has `title`. That is an `@IBAction` only a button uses.
    public static func find(action: String, title: String, in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand {
        let selector = Selector(action)
        var items: [NSMenuItem] = []
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if item.action == selector, !item.hasSubmenu { items.append(item) }
                if let submenu = item.submenu { collect(submenu) }
            }
        }
        if let menu = mainMenu ?? NSApp?.mainMenu { collect(menu) }
        guard items.count < 2 else { throw ErgonMenuUnavailable(cause: .ambiguous, command: title) }
        return resolve(items.first ?? NSMenuItem(title: title, action: selector, keyEquivalent: ""), windows: windows)
    }

    private static func resolve(_ item: NSMenuItem, windows: [NSWindow]?) -> ErgonMenuCommand {
        guard let action = item.action else { return ErgonMenuCommand(item: item, target: nil, window: nil, isEnabled: false) }
        if let target = item.target {
            // An item with its own target. Ask the target when it can say; otherwise the item's
            // own state is the answer, which is how SwiftUI's `.disabled` arrives.
            if let answer = validation(of: target, for: item) {
                return ErgonMenuCommand(item: item, target: target, window: nil, isEnabled: answer)
            }
            item.menu?.update()
            return ErgonMenuCommand(item: item, target: target, window: nil, isEnabled: item.isEnabled)
        }
        // The system keeps small windows of its own above a document, such as the Writing Tools
        // button next to a selection. A menu command never goes to a window that cannot be main.
        let ordered = windows ?? ErgonLiveObject.frontToBack
        let front = ordered.first(where: \.canBecomeMain) ?? ordered.first(where: \.canBecomeKey) ?? ordered.first
        guard let target = responders(from: front).first(where: { $0.responds(to: action) }) else {
            return ErgonMenuCommand(item: item, target: nil, window: front, isEnabled: false)
        }
        let inWindow = target is NSApplication || target === NSApp?.delegate || target is NSDocumentController ? nil : front
        return ErgonMenuCommand(item: item, target: target, window: inWindow, isEnabled: validation(of: target, for: item) ?? true)
    }

    /// Sends the item's action to its target, as a click on the item would.
    public func perform() throws {
        guard isEnabled, let target, let action = item.action, let app = NSApp, app.sendAction(action, to: target, from: item) else {
            throw ErgonMenuUnavailable(cause: waitsForFocus ? .needsFocus : .disabled, command: Self.path(of: item))
        }
    }

    /// Where an action with no target goes, in AppKit's order: the first responder and up, the
    /// window, its delegate, the document, the app, its delegate, the document controller.
    private static func responders(from window: NSWindow?) -> [AnyObject] {
        var chain: [AnyObject] = []
        func add(_ object: AnyObject?) {
            // A loop, not `contains(where:)`: Swift 6.3 reads sending `object` into that closure
            // as a data race in an optimized build.
            guard let object else { return }
            for known in chain where known === object { return }
            chain.append(object)
        }
        if let window {
            var responder = window.firstResponder
            while let next = responder {
                add(next)
                // A view controller sits between its view and the next view.
                responder = next.nextResponder
            }
            add(window)
            add(window.delegate)
            add(window.windowController)
            add(window.windowController?.document)
        }
        add(NSApp)
        add(NSApp?.delegate)
        add(NSDocumentController.shared)
        return chain
    }

    /// The target's own answer, or nil when it has no say.
    private static func validation(of target: AnyObject, for item: NSMenuItem) -> Bool? {
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        return nil
    }

    /// `Save As…`, `Save As...` and `save as` are the same title to a person.
    private static func same(_ title: String, _ wanted: String) -> Bool {
        func plain(_ text: String) -> String {
            var plain = text.replacingOccurrences(of: "\u{2026}", with: "...").trimmingCharacters(in: .whitespaces).lowercased()
            while plain.hasSuffix("...") { plain.removeLast(3) }
            return plain.trimmingCharacters(in: .whitespaces)
        }
        return plain(title) == plain(wanted)
    }

    /// SwiftUI takes the action off a button whose `.disabled` is true, and every button that
    /// reads a focused value is that while the app is in the background.
    var waitsForFocus: Bool { item.action == nil && item.target == nil && NSApp?.isActive == false }

    /// The item's titles from the menu bar down, as the user reads them.
    public var name: String { Self.path(of: item) }

    private static func path(of item: NSMenuItem) -> String {
        var titles = [item.title]
        var menu = item.menu
        while let current = menu, let parent = current.supermenu {
            titles.insert(current.title, at: 0)
            menu = parent
        }
        return name(titles)
    }
}

extension DynamicTool {
    /// A write that runs one command of the app's main menu, after approval.
    ///
    /// - The call is refused with `command_unavailable`, before anyone is asked, when the menu
    ///   item is disabled or missing.
    /// - The approval is for the window that was in front when the prompt appeared. Another
    ///   window in front at approval means nothing runs, and the client gets `context_changed`.
    /// - The item is validated again right before it runs.
    /// - An undo step the command leaves is named after the menu item when the app gave it none.
    public static func menuCommand(_ name: String, description: String, path: [String]) -> DynamicTool {
        menuCommand(name, description: description, title: path.last ?? name, label: ErgonMenuCommand.name(path)) {
            try ErgonMenuCommand.find(path)
        }
    }

    /// The same for a command known by the action it sends, such as `sortLines:`. This is what
    /// `ergon add --receiver menu` generates for an `@IBAction`: it keeps working when the menu
    /// is in another language. `title` is the English name for the prompt and for Undo.
    public static func menuCommand(_ name: String, description: String, action: String, title: String) -> DynamicTool {
        menuCommand(name, description: description, title: title, label: title) {
            try ErgonMenuCommand.find(action: action, title: title)
        }
    }

    private static func menuCommand(
        _ name: String, description: String, title: String, label: String,
        find: @escaping @MainActor @Sendable () throws -> ErgonMenuCommand
    ) -> DynamicTool {
        let plain = title.replacingOccurrences(of: "\u{2026}", with: "").replacingOccurrences(of: "...", with: "")
        return DynamicTool.approvalRequired(
            name, description: description, inputs: [],
            preview: { _ in ActionPreview(title: plain, detail: "Runs the menu command \(label), as if you had chosen it from the menu.") },
            run: { @MainActor _ -> String in
                // No suspension between the check of the pin, the validation and the action.
                try ErgonPinnedContext.verify()
                try find().perform()
                return "Ran \(label)."
            }
        )
        .checked { _ in
            try await MainActor.run {
                let command = try find()
                guard command.isEnabled else { throw ErgonMenuUnavailable(cause: command.waitsForFocus ? .needsFocus : .disabled, command: label) }
            }
        }
        .registersUndo(as: plain) { try? find().window }
        .pinnedToReceiver { (try? find().window) ?? NSApp }
        // The `mcp` process has no menu bar.
        .runningAppOnly()
    }

    /// The same tool, refused before anyone is asked when the app would show the action's menu
    /// item disabled. For an action bound with `--receiver` that is also a menu command, such as
    /// an `@IBAction`: `receiver` is the object the action runs on, and it is asked the way the
    /// menu asks it, with `validateMenuItem(_:)` or `validateUserInterfaceItem(_:)`.
    ///
    /// An object that implements neither has no rule, and the tool is unchanged.
    public func enabledLikeItsMenuItem(
        _ selector: String, title: String, of receiver: @escaping @MainActor @Sendable () throws -> AnyObject?
    ) -> DynamicTool {
        checked { _ in
            try await MainActor.run {
                guard let target = try receiver() else { return }
                let item = NSMenuItem(title: title, action: Selector(selector), keyEquivalent: "")
                item.target = target
                let enabled: Bool
                if let validator = target as? NSMenuItemValidation {
                    enabled = validator.validateMenuItem(item)
                } else if let validator = target as? NSUserInterfaceValidations {
                    enabled = validator.validateUserInterfaceItem(item)
                } else {
                    enabled = true
                }
                guard enabled else { throw ErgonMenuUnavailable(cause: .disabled, command: title) }
            }
        }
    }
}
#endif
