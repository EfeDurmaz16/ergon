/// The words of a message that start with "@".
func mentions(in message: String) -> [String] { message.split(separator: " ").filter { $0.hasPrefix("@") }.map(String.init) }
