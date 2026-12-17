/// A unified diff with three lines of context, enough to review every change before it is written.
public func unifiedDiff(old: String?, new: String?, path: String) -> String {
    let a = old.map(splitLines) ?? []
    let b = new.map(splitLines) ?? []
    if a == b, (old == nil) == (new == nil) { return "" }

    // Longest common subsequence table. Files here are small (sources, manifests).
    let n = a.count, m = b.count
    var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    if n > 0, m > 0 {
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
    }
    enum Op { case same(String), remove(String), add(String) }
    var ops: [Op] = []
    var i = 0, j = 0
    while i < n || j < m {
        if i < n, j < m, a[i] == b[j] { ops.append(.same(a[i])); i += 1; j += 1 }
        else if i < n, j == m || table[i + 1][j] >= table[i][j + 1] { ops.append(.remove(a[i])); i += 1 }
        else { ops.append(.add(b[j])); j += 1 }
    }

    var out = ["--- \(old == nil ? "/dev/null" : "a/" + path)", "+++ \(new == nil ? "/dev/null" : "b/" + path)"]
    let changed = ops.indices.filter { if case .same = ops[$0] { return false } else { return true } }
    var index = 0
    while index < changed.count {
        var start = max(0, changed[index] - 3)
        var end = min(ops.count, changed[index] + 4)
        while index + 1 < changed.count, changed[index + 1] - 3 <= end {
            index += 1
            end = min(ops.count, changed[index] + 4)
        }
        start = max(0, start)
        var oldStart = 1, newStart = 1
        for op in ops[..<start] {
            switch op {
            case .same: oldStart += 1; newStart += 1
            case .remove: oldStart += 1
            case .add: newStart += 1
            }
        }
        var oldCount = 0, newCount = 0
        var lines: [String] = []
        for op in ops[start..<end] {
            switch op {
            case let .same(text): lines.append(" " + text); oldCount += 1; newCount += 1
            case let .remove(text): lines.append("-" + text); oldCount += 1
            case let .add(text): lines.append("+" + text); newCount += 1
            }
        }
        out.append("@@ -\(oldCount == 0 ? oldStart - 1 : oldStart),\(oldCount) +\(newCount == 0 ? newStart - 1 : newStart),\(newCount) @@")
        out += lines
        index += 1
    }
    return out.joined(separator: "\n") + "\n"
}

private func splitLines(_ text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last == "" { lines.removeLast() }
    return lines
}
