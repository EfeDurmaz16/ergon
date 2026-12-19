import Foundation

// Which bindable candidates a developer most likely wants as tools, best first.
//
// A scan of a real app returns hundreds of bindable members, most of them view plumbing. The
// score is a sum of small, named signals read from the report alone. It orders the list and
// explains itself; it never selects anything and never hides a candidate.

/// One bindable candidate with its place in the ranking.
public struct RankedCandidate: Codable, Sendable, Equatable {
    public var candidate: Candidate
    /// Higher is more likely to be a useful tool. Only the order matters, not the number.
    public var score: Int
    /// The signals that raised the score, strongest first, such as "App Intent" or "documented".
    public var reasons: [String]
    /// The signals that lowered it, strongest first, such as "view type".
    public var doubts: [String]
    /// The type the member belongs to, `App Intents` for intents, or `Top level`.
    public var group: String

    /// One short line that says why this candidate is where it is: "App Intent, documented".
    public var why: String {
        if reasons.isEmpty { return doubts.isEmpty ? "no strong signal" : "low: " + doubts.prefix(2).joined(separator: ", ") }
        return reasons.prefix(3).joined(separator: ", ")
    }
}

/// The ranked candidates of one type, in ranking order.
public struct CandidateGroup: Codable, Sendable, Equatable {
    public var name: String
    /// The best score in the group. Groups are ordered by it.
    public var score: Int
    public var candidates: [RankedCandidate]
}

public enum Relevance {
    public static let appIntentsGroup = "App Intents"
    public static let topLevelGroup = "Top level"

    /// Every bindable candidate, best first. Ties keep the report's order (file, line, column).
    public static func ranked(_ report: ScanReport) -> [RankedCandidate] {
        let all = report.candidates.enumerated().filter { $0.element.binding.status == .bindable }
            .map { (offset: $0.offset, ranked: rank($0.element)) }
        return all.sorted { ($1.ranked.score, $0.offset) < ($0.ranked.score, $1.offset) }.map(\.ranked)
    }

    /// The ranking grouped by type. Groups are ordered by their best candidate, so the type that
    /// holds the most useful member comes first, and each group keeps ranking order inside.
    public static func grouped(_ report: ScanReport) -> [CandidateGroup] {
        var order: [String] = []
        var groups: [String: [RankedCandidate]] = [:]
        for item in ranked(report) {
            if groups[item.group] == nil { order.append(item.group) }
            groups[item.group, default: []].append(item)
        }
        return order.map { CandidateGroup(name: $0, score: groups[$0]?.first?.score ?? 0, candidates: groups[$0] ?? []) }
    }

    /// The score of one candidate with the signals behind it. Works on any candidate; the
    /// ranking only lists bindable ones.
    public static func rank(_ candidate: Candidate) -> RankedCandidate {
        var signals: [(points: Int, text: String)] = []
        func add(_ points: Int, _ text: String) { signals.append((points, text)) }

        let path = candidate.qualifiedName.split(separator: ".").map(String.init)
        let member = candidate.signature.name
        let owner = candidate.kind == .appIntent ? nil : path.dropLast().last
        let receiver = candidate.binding.receiver

        if candidate.kind == .appIntent {
            add(40, "App Intent")
            if candidate.appIntent?.isDiscoverable == "false" { add(-15, "hidden from Shortcuts") }
        }
        if let text = candidate.docComment?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            add(15, "documented")
        } else if candidate.appIntent?.description != nil {
            add(15, "documented")
        }
        // A model chooses a tool by its description; one with nothing to say starts behind.
        if candidate.thinDescription != nil { add(-8, "thin description") }
        if candidate.signature.accessLevel == "public" || candidate.signature.accessLevel == "open" { add(8, "public") }

        // The type it lives on.
        if let owner {
            if let suffix = viewSuffixes.first(where: { owner.hasSuffix($0) }) {
                add(-35, suffix == "View" || suffix == "Cell" ? "view type" : "UI plumbing type")
            } else if modelSuffixes.contains(where: { owner.hasSuffix($0) }) {
                add(12, "app model type")
            }
        }
        if receiver.strategies.first == .valueInput || owner.map(isFrameworkType) == true {
            add(-15, "helper on a general value type")
        }
        if let base = receiver.liveBase {
            if viewBases.contains(base) { add(-25, "member of a view or window") }
            else if receiver.strategies.first == .liveObject { add(-4, "needs an open document or window") }
        }
        let folders = Set(candidate.file.split(separator: "/").dropLast().map { $0.lowercased() })
        if !folders.isDisjoint(with: modelFolders) { add(8, "in a model folder") }
        if !folders.isDisjoint(with: viewFolders) { add(-12, "in a view folder") }

        // Its shape.
        let inputs = candidate.binding.inputs.filter { $0.name != "self" }
        let required = inputs.filter(\.required).count
        switch required {
        case 0...2: add(8, required == 0 ? "no required input" : required == 1 ? "1 input" : "2 inputs")
        case 3...4: break
        default: add(-10, "\(required) required inputs")
        }
        if let output = candidate.binding.output, output != .void {
            add(8, "returns a value")
            if case .object = unwrapped(output) { add(4, "returns a struct") }
            if case .entity = unwrapped(output) { add(4, "returns an entity") }
        }
        if candidate.kind == .computedProperty { add(-6, "property") }

        // Things that are almost never a tool.
        if plumbingNames.contains(member) { add(-60, "protocol plumbing") }
        if lifecyclePrefixes.contains(where: { member.hasPrefix($0) }) { add(-50, "lifecycle or delegate callback") }
        let attributes = Set(candidate.signature.attributes.map { $0.split(separator: "(").first.map(String.init) ?? $0 })
        if attributes.contains("@IBAction") || attributes.contains("@objc") { add(-20, "menu or button handler") }
        if candidate.signature.attributes.contains(where: { $0.hasPrefix("override") }) || candidate.signature.text.contains("override ") {
            add(-30, "override")
        }
        if member.hasPrefix("_") { add(-25, "underscore name") }
        if !member.contains(where: \.isLetter) { add(-60, "operator") }
        if candidate.conditions.contains(where: { $0.contains("DEBUG") || $0.contains("targetEnvironment") }) { add(-30, "debug only") }
        if candidate.signature.parameters.contains(where: { senderNames.contains($0.name) }) { add(-20, "takes a sender") }

        let group = candidate.kind == .appIntent ? appIntentsGroup
            : path.count > 1 ? path.dropLast().joined(separator: ".") : topLevelGroup
        return RankedCandidate(
            candidate: candidate, score: signals.reduce(0) { $0 + $1.points },
            reasons: signals.filter { $0.points > 0 }.sorted { $0.points > $1.points }.map(\.text),
            doubts: signals.filter { $0.points < 0 }.sorted { $0.points < $1.points }.map(\.text), group: group)
    }

    private static func unwrapped(_ type: ErgonType) -> ErgonType {
        switch type {
        case let .optional(inner), let .array(inner): return unwrapped(inner)
        default: return type
        }
    }

    /// `NSString`, `CGRect`, `String`: an extension of a type the app does not own.
    private static func isFrameworkType(_ name: String) -> Bool {
        if standardTypes.contains(name) { return true }
        return ["NS", "UI", "CG", "CA"].contains { name.hasPrefix($0) && name.dropFirst(2).first?.isUppercase == true }
    }

    private static let standardTypes: Set<String> = ["String", "Substring", "StringProtocol", "Array", "Collection", "Sequence", "Dictionary",
                                                     "Set", "Int", "Double", "Bool", "Date", "URL", "Data", "Optional", "Range", "FormatStyle",
                                                     "Character", "BinaryInteger", "Comparable", "Equatable", "RangeReplaceableCollection"]
    private static let viewSuffixes = ["View", "Cell", "ViewController", "WindowController", "Controller", "Delegate", "Coordinator",
                                       "Representable", "Window", "Panel", "Toolbar", "Button", "Field", "Popover", "MenuItem", "Menu"]
    private static let modelSuffixes = ["Store", "Service", "Manager", "Repository", "Model", "Client", "Library", "Database",
                                        "Provider", "Engine", "Document", "History", "Settings", "Catalog", "Index"]
    private static let viewBases: Set<String> = ["NSView", "NSTextView", "NSText", "NSWindow", "NSPanel", "NSWindowController",
                                                 "NSViewController", "UIView", "UIViewController", "NSResponder", "NSControl"]
    private static let modelFolders: Set<String> = ["models", "model", "services", "service", "stores", "store", "domain", "core", "data", "intents"]
    private static let viewFolders: Set<String> = ["views", "view", "ui", "components", "controls", "windows", "viewcontrollers"]
    private static let plumbingNames: Set<String> = ["description", "debugDescription", "hashValue", "hash", "body", "id", "customMirror",
                                                     "errorDescription", "failureReason", "recoverySuggestion", "helpAnchor", "rawValue",
                                                     "startIndex", "endIndex", "isEmpty", "count", "encode", "makeBody", "makeNSView",
                                                     "updateNSView", "makeUIView", "updateUIView", "makeCoordinator", "main"]
    private static let lifecyclePrefixes = ["viewDid", "viewWill", "awakeFromNib", "windowDid", "windowWill", "windowShould", "applicationDid",
                                            "applicationWill", "applicationShould", "validateMenuItem", "validateUserInterfaceItem",
                                            "controlTextDid", "textDid", "textView", "tableView", "outlineView", "collectionView",
                                            "numberOfRows", "menuWill", "menuDid", "mouseDown", "mouseUp", "mouseDragged", "keyDown", "keyUp",
                                            "draw", "layout", "prepare", "observeValue", "restoreState", "encodeRestorableState"]
    private static let senderNames: Set<String> = ["sender", "notification", "event", "gesture", "gestureRecognizer"]
}

extension ReportRenderer {
    /// The ranking as text: the best `limit` bindable candidates grouped by type, each with its
    /// reason and the `ergon add` line to paste. `limit` nil lists all of them.
    public static func ranked(_ report: ScanReport, limit: Int? = 20) -> String {
        let all = Relevance.ranked(report)
        let shown = Set((limit.map { Array(all.prefix($0)) } ?? all).map(\.candidate.id))
        var out: [String] = []
        for group in Relevance.grouped(report) {
            let members = group.candidates.filter { shown.contains($0.candidate.id) }
            if members.isEmpty { continue }
            out.append(group.name)
            for item in members {
                let name = item.candidate.qualifiedName.split(separator: ".").last.map(String.init) ?? item.candidate.qualifiedName
                let inputs = item.candidate.binding.inputs.map { "\($0.name): \($0.type.shortDescription)\($0.required ? "" : "?")" }
                out.append("  \(name)(\(inputs.joined(separator: ", "))) -> \(item.candidate.binding.output?.shortDescription ?? "?")")
                out.append("      why   \(item.why)")
                out.append("      add   \(addCommand(item.candidate))")
            }
        }
        if all.count > shown.count {
            out.append("")
            out.append("\(shown.count) of \(all.count) bindable candidates shown, best first. The rest rank lower: view plumbing, callbacks, undocumented members.")
        }
        return out.joined(separator: "\n")
    }
}
