/// The most cells the line-up table may have (about 32 MB of integers).
let diffTableLimit = 4_000_000

/// A unified diff with three lines of context, enough to review every change before it is written.
public func unifiedDiff(old: String?, new: String?, path: String) -> String {
    let a = old.map(splitLines) ?? []
    let b = new.map(splitLines) ?? []
    if a == b, (old == nil) == (new == nil) { return "" }

    // For a long file the lines both sides start and end with are set aside first: an edit to a
    // 40,000 line project file or client config touches a few of them, and the table is n by m.
    // Small files are lined up whole, as they always were.
    var head = 0, tail = 0
    if a.count * b.count > diffTableLimit {
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
    }
    let midA = Array(a[head..<a.count - tail]), midB = Array(b[head..<b.count - tail])

    enum Op { case same(String), remove(String), add(String) }
    var ops: [Op] = a[..<head].map { .same($0) }
    let n = midA.count, m = midB.count
    if n * m > diffTableLimit {
        // Too much changed to line up cheaply: the old lines, then the new ones.
        ops += midA.map { .remove($0) } + midB.map { .add($0) }
    } else {
        // Longest common subsequence table.
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = midA[i] == midB[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, midA[i] == midB[j] { ops.append(.same(midA[i])); i += 1; j += 1 }
            else if i < n, j == m || table[i + 1][j] >= table[i][j + 1] { ops.append(.remove(midA[i])); i += 1 }
            else { ops.append(.add(midB[j])); j += 1 }
        }
    }
    ops += a[(a.count - tail)...].map { .same($0) }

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
