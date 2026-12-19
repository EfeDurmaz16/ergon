import Foundation

// What a write would change, shown in the approval prompt before the user approves.
// `ergon add --show-changes` generates the calls.

/// A value a SwiftUI window edits through a binding, such as a `FileDocument` struct. A struct
/// has no identity, so the window attaches this box and generated code reads and writes through it.
///
/// `.ergonLive($document)` on a view creates and attaches one. `ErgonLiveObject.current` finds
/// the one of the front window.
@MainActor
public final class ErgonLiveValue<Value>: ErgonAnyLiveValue {
    private var read: () -> Value
    private var write: (Value) -> Void

    /// A box that reads and writes through these two closures. `.ergonLive(_:)` makes one for you.
    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        read = get
        write = set
    }

    /// The value the window shows now. Setting it goes through the binding, so the window
    /// updates and, in a `DocumentGroup`, the change is on the undo stack.
    public var value: Value {
        get { read() }
        set { write(newValue) }
    }

    /// Points the box at a newer binding to the same value.
    package func rebind(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        read = get
        write = set
    }

    package var anyValue: Any { read() }
}

/// A live value of any type.
@MainActor
package protocol ErgonAnyLiveValue: AnyObject {
    var anyValue: Any { get }
}

extension ActionPreview {
    /// The approval text for a change from `before` to `after`: which lines go and which come.
    ///
    /// Two strings are compared line by line. Any other value is compared property by property:
    /// a changed text property is shown line by line, a changed list element by element, and
    /// anything else as old and new value. `name` is what the change is in, such as the
    /// document's name.
    public static func changes<Value>(_ title: String, from before: Value, to after: Value, name: String? = nil, limit: Int = 60) -> ActionPreview {
        let head = name.map { $0 + ": " } ?? ""
        if let before = before as? String, let after = after as? String {
            let diff = TextChanges(before: before, after: after)
            return ActionPreview(title: title, detail: head + diff.text(limit: limit))
        }
        var parts: [String] = []
        let old = Array(Mirror(reflecting: before).children)
        let new = Array(Mirror(reflecting: after).children)
        if old.isEmpty || old.count != new.count {
            let (a, b) = (String(reflecting: before), String(reflecting: after))
            if a != b { parts.append("\(clip(a)) -> \(clip(b))") }
        } else {
            for (index, (was, now)) in zip(old, new).enumerated() {
                let label = was.label.map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 } ?? "\(index)"
                if let a = was.value as? String, let b = now.value as? String {
                    if a != b { parts.append("\(label): " + TextChanges(before: a, after: b).text(limit: limit)) }
                } else if Mirror(reflecting: was.value).displayStyle == .collection {
                    let a = Mirror(reflecting: was.value).children.map { String(describing: $0.value) }
                    let b = Mirror(reflecting: now.value).children.map { String(describing: $0.value) }
                    if a != b { parts.append("\(label): " + TextChanges(before: a, after: b, unit: ("item", "items")).text(limit: limit)) }
                } else {
                    let (a, b) = (String(reflecting: was.value), String(reflecting: now.value))
                    if a != b { parts.append("\(label): \(clip(a)) -> \(clip(b))") }
                }
            }
        }
        return ActionPreview(title: title, detail: head + (parts.isEmpty ? L("This would change nothing.") : parts.joined(separator: "\n\n")))
    }

    private static func clip(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "[...]" : text
    }
}

/// A line by line comparison of two texts, for the approval prompt.
package struct TextChanges {
    /// One shown line: removed, added, or unchanged between two changes.
    package enum Line: Equatable {
        case removed(String)
        case added(String)
        case same(String)
    }

    package var lines: [Line] = []
    /// The 1-based number of the first line that differs, in the old text.
    package var firstLine = 1
    package var removed = 0
    package var added = 0
    private var unit = ("line", "lines")

    package init(before: String, after: String) {
        func split(_ text: String) -> [String] {
            text.isEmpty ? [] : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        }
        self.init(before: split(before), after: split(after), unit: ("line", "lines"))
    }

    package init(before: [String], after: [String], unit: (String, String)) {
        self.unit = unit
        // Only the part between the first and the last difference is compared.
        var head = 0
        while head < before.count, head < after.count, before[head] == after[head] { head += 1 }
        var tail = 0
        while tail < before.count - head, tail < after.count - head, before[before.count - 1 - tail] == after[after.count - 1 - tail] { tail += 1 }
        let old = Array(before[head..<(before.count - tail)])
        let new = Array(after[head..<(after.count - tail)])
        firstLine = head + 1
        guard old.count * new.count <= 4_000_000 else {
            // Too large to line up: everything between the two ends is shown as replaced.
            lines = old.map(Line.removed) + new.map(Line.added)
            (removed, added) = (old.count, new.count)
            return
        }
        var gone = Set<Int>()
        var come = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case let .remove(offset, _, _): gone.insert(offset)
            case let .insert(offset, _, _): come.insert(offset)
            }
        }
        var (i, j) = (0, 0)
        while i < old.count || j < new.count {
            if i < old.count, gone.contains(i) { lines.append(.removed(old[i])); i += 1 }
            else if j < new.count, come.contains(j) { lines.append(.added(new[j])); j += 1 }
            else if i < old.count { lines.append(.same(old[i])); i += 1; j += 1 }
            else { break }
        }
        (removed, added) = (gone.count, come.count)
    }

    package var isEmpty: Bool { removed == 0 && added == 0 }

    // One whole sentence per case, so each language can order and inflect it its own way.
    private var lineSummary: String {
        if added == 0 {
            return removed == 1 ? L("1 line removed, from line %lld.", firstLine) : L("%1$lld lines removed, from line %2$lld.", removed, firstLine)
        }
        if removed == 0 {
            return added == 1 ? L("1 line added, from line %lld.", firstLine) : L("%1$lld lines added, from line %2$lld.", added, firstLine)
        }
        return removed == 1
            ? L("1 line removed, %1$lld added, from line %2$lld.", added, firstLine)
            : L("%1$lld lines removed, %2$lld added, from line %3$lld.", removed, added, firstLine)
    }

    private var itemSummary: String {
        if added == 0 { return removed == 1 ? L("1 item removed.") : L("%lld items removed.", removed) }
        if removed == 0 { return added == 1 ? L("1 item added.") : L("%lld items added.", added) }
        return removed == 1 ? L("1 item removed, %lld added.", added) : L("%1$lld items removed, %2$lld added.", removed, added)
    }

    /// "3 lines removed, 1 added." and the lines, removed ones marked `-` and added ones `+`.
    package func text(limit: Int = 60) -> String {
        guard !isEmpty else { return L("This would change nothing.") }
        let summary = unit.0 == "line" ? lineSummary : itemSummary
        func isChange(_ index: Int) -> Bool {
            guard lines.indices.contains(index) else { return false }
            if case .same = lines[index] { return false }
            return true
        }
        var shown: [String] = []
        for (index, line) in lines.enumerated() {
            switch line {
            case .removed(let text): shown.append("- " + text)
            case .added(let text): shown.append("+ " + text)
            case .same(let text):
                // An unchanged line is shown next to a change. Longer stretches add nothing.
                if isChange(index - 1) || isChange(index + 1) { shown.append("  " + text) }
                else if shown.last != "  ..." { shown.append("  ...") }
            }
        }
        if shown.count > limit { shown = Array(shown.prefix(limit)) + [L("[%lld more]", shown.count - limit)] }
        return summary + "\n\n" + shown.joined(separator: "\n")
    }
}
