import Foundation
import SwiftParser
import SwiftSyntax

/// A command of the app's main menu, read from a storyboard, a xib or SwiftUI `Commands`.
///
/// A menu command is a feature the app already ships: it has a name the user knows, a place to
/// run and a rule for when it is available. `ergon add "menu:File > Export"` exposes one as a
/// write that goes through the menu item, so it is refused while the item is disabled.
public struct MenuCommandFound: Codable, Sendable, Equatable {
    /// The titles from the menu bar down, such as `["Text", "Lines", "Sort"]`. The base
    /// language of the file; the running app is matched by these titles.
    public var path: [String]
    /// The Objective-C action the item sends, when the file says so. SwiftUI buttons have none.
    public var action: String?
    /// The file the item was found in, relative to the scan root.
    public var file: String
    public var line: Int

    /// The id `ergon add` takes for this command.
    public var id: String { MenuCommands.id(path) }
}

public enum MenuCommands {
    public static let idPrefix = "menu:"

    public static func id(_ path: [String]) -> String {
        idPrefix + path.joined(separator: " > ")
    }

    /// The title path of a `menu:` id, or nil for any other id.
    public static func path(ofID id: String) -> [String]? {
        guard id.hasPrefix(idPrefix) else { return nil }
        let titles = id.dropFirst(idPrefix.count).components(separatedBy: ">")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return titles.count >= 2 && !titles.contains("") ? titles : nil
    }

    /// The candidate that stands for a menu command. It has no source declaration: the running
    /// app finds the item by its titles. No inputs, no result.
    public static func candidate(path: [String]) -> Candidate {
        let title = path.last ?? ""
        return Candidate(
            id: id(path), kind: .function, file: "", line: 0, column: 0, moduleHint: nil,
            qualifiedName: path.joined(separator: " > "), conditions: [],
            signature: Signature(
                name: toolName(title), text: "menu command " + path.joined(separator: " > "), parameters: [], returnType: nil,
                isAsync: false, throwsKind: .none, thrownType: nil, genericParameters: [], whereClause: nil,
                attributes: [], accessLevel: "internal", effectiveAccessLevel: "internal", isStatic: false, isMutating: false,
                hasSetter: nil),
            appIntent: nil,
            binding: Binding(status: .bindable, inputs: [], omittedParameters: [], output: nil,
                             receiver: Receiver(kind: .none, type: nil, strategies: [], instanceName: nil, valueType: nil, caveat: nil),
                             issues: []),
            effect: "unknown", effectHints: [], docComment: nil)
    }

    /// `Sort Lines…` as `sortLines`.
    public static func toolName(_ title: String) -> String {
        let words = title.split { !($0.isLetter || $0.isNumber) }.filter { $0.allSatisfy(\.isASCII) }
        guard let first = words.first else { return "menuCommand" }
        let name = first.lowercased() + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        return name.first?.isLetter == true ? name : "menu" + name
    }

    /// Every command of the main menu that the files under `root` declare, in file order.
    /// Menus built in code with `NSMenuItem` are not read: their actions are `@objc` members,
    /// which `ergon scan` lists and `ergon add --receiver menu` exposes.
    public static func find(root: String) -> [MenuCommandFound] {
        let base = URL(fileURLWithPath: root).resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        let skipped: Set<String> = ["build", "DerivedData", "Pods", "Carthage", "node_modules", "Tests", "SourcePackages", "checkouts"]
        var found: [MenuCommandFound] = []
        var files: [URL] = []
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) || url.lastPathComponent.hasSuffix("Tests") {
                walker.skipDescendants()
                continue
            }
            // Only the base language: a translated storyboard repeats every item under other titles.
            if url.pathExtension == "lproj", !["Base.lproj", "en.lproj"].contains(url.lastPathComponent) {
                walker.skipDescendants()
                continue
            }
            if ["storyboard", "xib", "swift"].contains(url.pathExtension) { files.append(url) }
        }
        for url in files.sorted(by: { $0.path < $1.path }) {
            let full = url.resolvingSymlinksInPath().path
            let relative = full.hasPrefix(base.path + "/") ? String(full.dropFirst(base.path.count + 1)) : full
            if url.pathExtension == "swift" {
                guard let source = try? String(contentsOf: url, encoding: .utf8), source.contains("CommandMenu") || source.contains("CommandGroup") else { continue }
                let tree = Parser.parse(source: source)
                let visitor = CommandsVisitor(file: relative, converter: SourceLocationConverter(fileName: relative, tree: tree))
                visitor.walk(tree)
                found += visitor.found
            } else if let data = try? Data(contentsOf: url) {
                let reader = InterfaceMenuReader(file: relative)
                let parser = XMLParser(data: data)
                parser.delegate = reader
                parser.parse()
                found += reader.found
            }
        }
        return found
    }
}

/// Reads `<menu systemMenu="main">` from Interface Builder XML.
private final class InterfaceMenuReader: NSObject, XMLParserDelegate {
    let file: String
    var found: [MenuCommandFound] = []
    private var inMain = 0
    /// Open `<menuItem>` elements inside the main menu: title, action, and whether it has a submenu.
    private var items: [(title: String, action: String?, isMenu: Bool, line: Int)] = []

    init(file: String) { self.file = file }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "menu":
            if inMain > 0 {
                inMain += 1
                if !items.isEmpty { items[items.count - 1].isMenu = true }
            } else if attributes["systemMenu"] == "main" || attributes["key"] == "mainMenu" {
                inMain = 1
            }
        case "menuItem" where inMain > 0:
            items.append((attributes["isSeparatorItem"] == "YES" ? "" : attributes["title"] ?? "", nil, false, parser.lineNumber))
        case "action" where inMain > 0 && !items.isEmpty:
            items[items.count - 1].action = attributes["selector"]
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard inMain > 0 else { return }
        if name == "menu" { inMain -= 1 }
        if name == "menuItem", let item = items.popLast(), !item.isMenu, !item.title.isEmpty, !items.isEmpty, !items.contains(where: { $0.title.isEmpty }) {
            found.append(MenuCommandFound(path: items.map(\.title) + [item.title], action: item.action, file: file, line: item.line))
        }
    }
}

/// Reads `CommandMenu("Title") { Button("Title") { ... } }` and `CommandGroup` from SwiftUI.
private final class CommandsVisitor: SyntaxVisitor {
    let file: String
    let converter: SourceLocationConverter
    var found: [MenuCommandFound] = []
    private var titles: [String] = []
    /// One entry per open call: whether it pushed a title.
    private var pushed: [Bool] = []

    /// The menu a `CommandGroup` placement puts its buttons in. Placements of the app menu are
    /// left out: its title is the app's name, which the source does not say.
    private static let placements: [String: String] = [
        "newItem": "File", "saveItem": "File", "importExport": "File", "printItem": "File",
        "undoRedo": "Edit", "pasteboard": "Edit", "textEditing": "Edit", "textFormatting": "Format",
        "toolbar": "View", "sidebar": "View",
        "windowSize": "Window", "windowList": "Window", "singleWindowList": "Window", "windowArrangement": "Window",
        "help": "Help",
    ]

    init(file: String, converter: SourceLocationConverter) {
        self.file = file
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    private func literal(_ expression: ExprSyntax?) -> String? {
        guard let string = expression?.as(StringLiteralExprSyntax.self), string.segments.count == 1,
              let text = string.segments.first?.as(StringSegmentSyntax.self) else { return nil }
        return text.content.text
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let callee = node.calledExpression.trimmedDescription
        let first = node.arguments.first
        var title: String?
        switch callee {
        case "CommandMenu":
            if titles.isEmpty { title = literal(first?.expression) }
        case "CommandGroup":
            if titles.isEmpty, let member = first?.expression.as(MemberAccessExprSyntax.self) {
                title = Self.placements[member.declName.baseName.text]
            }
        case "Menu":
            if !titles.isEmpty, first?.label == nil { title = literal(first?.expression) }
        case "Button":
            if !titles.isEmpty, first?.label == nil, let name = literal(first?.expression) {
                let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
                found.append(MenuCommandFound(path: titles + [name], action: nil, file: file, line: line))
            }
        default: break
        }
        if let title { titles.append(title) }
        pushed.append(title != nil)
        return .visitChildren
    }

    override func visitPost(_ node: FunctionCallExprSyntax) {
        if pushed.popLast() == true { titles.removeLast() }
    }
}
