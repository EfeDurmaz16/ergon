/// The first line of a text.
public func firstLine(of text: String) -> String {
    String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
}
