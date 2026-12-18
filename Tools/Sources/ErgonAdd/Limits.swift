import ErgonScan
import Foundation

/// Parses one `--limit input=spec` against the candidate's inputs.
///
/// The input's type decides what a range means:
/// - `Int`, `Double`: the value, `1...10`, `1...` or `...10`.
/// - `String`: the length in characters, `1...80`; or the allowed values, `hours|minutes`.
/// - String enum: a subset of its cases, `hours|minutes`.
/// - array: the most items, `...10`.
///
/// `input=none` removes the input's limit. Returns the input name and its limit, nil for `none`.
public func parseLimit(_ item: String, inputs: [BoundInput]) throws -> (String, ErgonManifest.Limit?) {
    guard let equals = item.firstIndex(of: "="), equals != item.startIndex else {
        throw AddError("--limit takes input=range, such as number=1...10. Got \(item).")
    }
    let name = String(item[..<equals])
    let spec = String(item[item.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
    guard let input = inputs.first(where: { $0.name == name }) else {
        let known = inputs.map(\.name).joined(separator: ", ")
        throw AddError("--limit names \(name), which is not an input. Inputs: \(known.isEmpty ? "none" : known)")
    }
    if spec == "none" { return (name, nil) }

    var type = input.type
    if case let .optional(inner) = type { type = inner }
    let swiftType: String
    var choices: [String]?
    switch type {
    case .integer: swiftType = "Int"
    case .number: swiftType = "Double"
    case .string: swiftType = "String"
    case let .enumeration(_, "string", cases), let .enumeration(_, "case", cases): swiftType = "String"; choices = cases.map(\.rawValue)
    case .array: swiftType = "[]"
    default: throw AddError("--limit \(name): \(type.shortDescription) inputs take no limits.")
    }

    var limit = ErgonManifest.Limit()
    if let dots = spec.range(of: "...") {
        let low = String(spec[..<dots.lowerBound]).trimmingCharacters(in: .whitespaces)
        let high = String(spec[dots.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !(low.isEmpty && high.isEmpty) else { throw AddError("--limit \(name): give at least one bound, such as 1... or ...10.") }
        func number(_ text: String) throws -> Double? {
            guard !text.isEmpty else { return nil }
            guard let value = Double(text), value.isFinite else { throw AddError("--limit \(name): \(text) is not a number.") }
            return value
        }
        func count(_ text: String) throws -> Int? {
            guard !text.isEmpty else { return nil }
            guard let value = Int(text), value >= 0 else { throw AddError("--limit \(name): \(text) is not a whole number of 0 or more.") }
            return value
        }
        switch swiftType {
        case "Int", "Double":
            limit.minimum = try number(low)
            limit.maximum = try number(high)
        case "String":
            guard choices == nil else { throw AddError("--limit \(name): an enum takes allowed cases, such as \(choices!.prefix(2).joined(separator: "|")).") }
            limit.minLength = try count(low)
            limit.maxLength = try count(high)
        default:
            guard low.isEmpty else { throw AddError("--limit \(name): an array takes only a maximum count, such as ...10.") }
            limit.maxItems = try count(high)
        }
    } else {
        guard swiftType == "String" else {
            throw AddError("--limit \(name): give a range such as \(swiftType == "[]" ? "...10" : "1...10").")
        }
        limit.allowed = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    }
    if let problem = limitProblem(limit, swiftType: swiftType, choices: choices) {
        throw AddError("--limit \(name): \(problem).")
    }
    return (name, limit)
}
