/// The first sentence of a text.
public func summary(of text: String) -> String {
    String(text.split(separator: ".", maxSplits: 1).first ?? "")
}
