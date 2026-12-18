/// The first letter of each word, in capitals.
func initials(of name: String) -> String {
    name.split(separator: " ").compactMap(\.first).map { String($0).uppercased() }.joined()
}
