import Foundation

// Members an AppKit or UIKit app exposes to the Objective-C runtime fall in three groups:
//
// 1. Plain work with JSON types (`@objc func wordCount() -> Int`). The usual rules bind these.
// 2. Members the system calls: lifecycle overrides, delegate and data source methods, and
//    notification, timer, event and AppleScript handlers. Their types are often fine, so without
//    this file some of them looked bindable. They are not tools: nobody asks an app to
//    "view did load".
// 3. Action methods (`@IBAction func export(_ sender: NSMenuItem)`). The parameter is the control
//    that sent the action. When the body never reads it, a one-line wrapper makes the action
//    callable. When the body reads it, the action needs the real control.
//
// Everything here is read from the declaration and, for the sender, from whether its name
// appears in the body.

enum SystemCallbacks {
    /// The single reason for a member the system calls, nil for anything else.
    static func reason(for member: MemberRaw) -> BindingIssue? {
        guard member.kind == .function, !member.enclosingPath.isEmpty else { return nil }
        func issue(_ message: String) -> BindingIssue {
            BindingIssue(code: .systemCallback, subject: "declaration", message: message,
                         fix: "nothing to fix: expose the function this one calls, or the value it shows, instead")
        }
        if validation.contains(member.name) {
            return issue("the system calls it to enable or disable a control (`\(member.name)`); it is not something a person asks for")
        }
        // The type of a parameter says who calls it.
        for parameter in member.parameters {
            guard let caller = callers[simpleName(parameter.model.type)] else { continue }
            return issue("\(caller) calls it with a `\(simpleName(parameter.model.type))`; it is not something a person asks for")
        }
        if member.isOverride, lifecycle.contains(member.name) || eventPrefixes.contains(where: { member.name.hasPrefix($0) }) {
            return issue("the system calls this override at its own moment (`\(member.name)`); it is not something a person asks for")
        }
        // `tableView(_:viewFor:row:)`, `numberOfRows(in:)`, `windowWillClose(_:)`: named after the
        // object that calls, and handed that object.
        // A parameter called `sender` is a caller only when the method is named after its type:
        // `applicationShouldTerminate(_ sender: NSApplication)`, not `menuAction(_ sender: NSMenuItem)`.
        let isAction = member.signature.attributes.contains("@IBAction")
        let frameworkParameters = member.parameters.filter { parameter in
            let type = simpleName(parameter.model.type)
            guard isFrameworkObject(type) else { return false }
            guard parameter.model.name == "sender" else { return true }
            let bare = String(type.dropFirst(2))
            return !isAction && member.name.hasPrefix(bare.prefix(1).lowercased() + bare.dropFirst())
        }
        if !frameworkParameters.isEmpty {
            let name = member.name
            let namedAfterCaller = delegatePrefixes.contains { name == $0 || (name.hasPrefix($0) && name.dropFirst($0.count).first?.isUppercase == true) }
            if namedAfterCaller || name.hasPrefix("numberOf") {
                let type = simpleName(frameworkParameters[0].model.type)
                return issue("a delegate or data source method: `\(type)` calls it; it is not something a person asks for")
            }
        }
        return nil
    }

    /// The reason for an action method's sender parameter that is not a JSON value, nil when
    /// `parameter` is not one.
    static func senderIssue(_ member: MemberRaw, parameter: Parameter) -> BindingIssue? {
        guard member.kind == .function, !member.enclosingPath.isEmpty else { return nil }
        // `@IBAction func export(_ item: NSMenuItem)` and `@objc func export(_ sender: NSMenuItem)`.
        let type = simpleName(parameter.type)
        let marked = member.signature.attributes.contains("@IBAction")
        guard member.parameters.count == 1, marked || parameter.name == "sender", type == "Any" || type == "AnyObject" || isFrameworkObject(type)
        else { return nil }
        let subject = "parameter \(parameter.name)"
        if member.parametersRead?.contains(parameter.name) == false {
            var issue = BindingIssue(code: .actionSender, subject: subject,
                                     message: "an action method: `\(parameter.name)` is the control that sent it, and the body never reads it",
                                     fix: "make the parameter optional (`\(type)?`), add the wrapper below, or if a menu item sends it add it with `--write --receiver menu`")
            issue.suggestion = wrapper(member, parameter: parameter, type: type)
            return issue
        }
        return BindingIssue(code: .actionSender, subject: subject,
                            message: "an action method that reads its sender: it needs the real `\(type)` that sent it, which a tool call does not have",
                            fix: "if a menu item sends it, add the menu command by title so the real item is passed (`ergon menus` lists them, then `ergon add \"menu:Menu > Item\" --write`); otherwise move the work into a function that takes the value it reads from the sender")
    }

    /// `func ergonExport() { export(NSMenuItem()) }`, for a sender the body never reads.
    private static func wrapper(_ member: MemberRaw, parameter: Parameter, type: String) -> String? {
        let signature = member.signature
        guard !signature.isStatic, signature.genericParameters.isEmpty, member.parameters.count == 1,
              signature.accessLevel != "private", signature.accessLevel != "fileprivate" else { return nil }
        let placeholder: String
        if type == "Any" || type == "AnyObject" { placeholder = "self" }
        else if constructible.contains(type) { placeholder = "\(type)()" }
        else { return nil }
        let owner = member.enclosingPath.joined(separator: ".")
        let label = parameter.label.map { "\($0): " } ?? ""
        let effects = (signature.isAsync ? " async" : "") + (signature.throwsKind == .none ? "" : " throws")
        let call = (signature.throwsKind == .none ? "" : "try ") + (signature.isAsync ? "await " : "") + "\(signature.name)(\(label)\(placeholder))"
        let result = signature.returnType.map { " -> \($0)" } ?? ""
        let attributes = signature.attributes.contains("@MainActor") ? "@MainActor " : ""
        return """
        // In \(member.file): calls the action without a control. The body never reads `\(parameter.name)`.
        extension \(owner) {
            \(attributes)func \(Suggestions.wrapperName(signature.name))()\(effects)\(result) { \(call) }
        }
        """
    }

    /// `NSMenuItem?`, `AppKit.NSMenuItem`, `any NSMenuItemValidation` → the bare name.
    static func simpleName(_ type: String) -> String {
        var text = type.trimmingCharacters(in: .whitespaces)
        for prefix in ["any ", "some "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        while text.hasSuffix("?") || text.hasSuffix("!") { text = String(text.dropLast()) }
        return text.split(separator: ".").last.map(String.init) ?? text
    }

    static func isFrameworkObject(_ type: String) -> Bool {
        guard type.count > 2, type.hasPrefix("NS") || type.hasPrefix("UI") || type.hasPrefix("WK") else { return false }
        return type.dropFirst(2).first?.isUppercase == true && !bridged.contains(type)
    }

    /// Foundation classes that are values, not callers.
    private static let bridged: Set<String> = ["NSString", "NSNumber", "NSArray", "NSDictionary", "NSDate", "NSData", "NSURL", "NSUUID",
                                               "NSRange", "NSPoint", "NSSize", "NSRect", "NSDecimalNumber", "NSAttributedString"]

    /// Parameter types that name who calls the method.
    private static let callers: [String: String] = [
        "Notification": "the system", "NSNotification": "the system",
        "Timer": "a timer", "NSTimer": "a timer", "CADisplayLink": "a display link",
        "NSEvent": "the event system", "UIEvent": "the event system", "UIPress": "the event system", "UITouch": "the event system",
        "NSScriptCommand": "the AppleScript system", "NSAppleEventDescriptor": "the Apple event system",
        "NSCoder": "state restoration or archiving",
        "NSGestureRecognizer": "a gesture recognizer", "NSClickGestureRecognizer": "a gesture recognizer",
        "NSPanGestureRecognizer": "a gesture recognizer", "NSMagnificationGestureRecognizer": "a gesture recognizer",
        "UIGestureRecognizer": "a gesture recognizer", "UITapGestureRecognizer": "a gesture recognizer",
        "UIPanGestureRecognizer": "a gesture recognizer", "UILongPressGestureRecognizer": "a gesture recognizer",
        "NSDraggingInfo": "drag and drop", "NSDraggingSession": "drag and drop",
    ]

    /// Overrides the system calls at its own moment.
    private static let lifecycle: Set<String> = [
        "viewDidLoad", "viewWillAppear", "viewDidAppear", "viewWillDisappear", "viewDidDisappear", "viewWillLayout", "viewDidLayout",
        "viewWillLayoutSubviews", "viewDidLayoutSubviews", "viewWillTransition", "loadView", "awakeFromNib", "prepareForReuse",
        "windowDidLoad", "windowWillLoad", "makeWindowControllers", "windowControllerDidLoadNib",
        "draw", "layout", "layoutSubviews", "updateLayer", "updateConstraints", "updateTrackingAreas", "viewDidMoveToWindow",
        "viewWillMove", "viewDidMoveToSuperview", "viewDidChangeEffectiveAppearance", "viewDidChangeBackingProperties",
        "resetCursorRects", "setFrameSize", "resize", "resizeSubviews", "didAddSubview", "willRemoveSubview",
        "becomeFirstResponder", "resignFirstResponder", "observeValue", "prepare", "encodeRestorableState", "restoreState",
        "invalidateRestorableState", "applicationDidFinishLaunching", "didChangeValue", "willChangeValue", "hitTest",
        "traitCollectionDidChange", "didReceiveMemoryWarning", "tile", "cursorUpdate", "flagsChanged", "magnify", "rotate", "swipe",
        "scrollWheel", "performKeyEquivalent", "performDragOperation", "draggingEntered", "draggingUpdated", "draggingExited",
        "prepareForDragOperation", "concludeDragOperation", "menuNeedsUpdate", "accessibilityPerformPress",
    ]
    private static let eventPrefixes = ["mouse", "rightMouse", "otherMouse", "key", "touches", "presses", "pressure", "smartMagnify"]
    private static let validation: Set<String> = ["validateMenuItem", "validateUserInterfaceItem", "validateToolbarItem"]

    /// How delegate and data source methods start: the object that calls them.
    private static let delegatePrefixes = [
        "application", "window", "tableView", "outlineView", "collectionView", "textView", "textField", "textStorage", "layoutManager",
        "control", "controlText", "menu", "toolbar", "splitView", "tabView", "scrollView", "webView", "browser", "popover", "sheet",
        "searchField", "comboBox", "tokenField", "pathControl", "stackView", "pageController", "sharingService", "userNotificationCenter",
        "savePanel", "panel", "document", "fontManager", "sound", "speechSynthesizer", "undoManager", "text", "numberOf",
    ]

    /// Controls with a plain `init()`, so a wrapper can hand one to an action that ignores it.
    private static let constructible: Set<String> = [
        "NSMenuItem", "NSButton", "NSControl", "NSSegmentedControl", "NSSearchField", "NSPopUpButton", "NSTextField", "NSSlider",
        "NSStepper", "NSSwitch", "NSColorWell", "NSComboBox", "NSDatePicker", "NSObject", "NSView", "NSTableView", "NSOutlineView",
        "UIButton", "UIControl", "UISwitch", "UISlider", "UIStepper", "UISegmentedControl", "UIBarButtonItem", "UIView", "UIMenuElement",
    ]
}
