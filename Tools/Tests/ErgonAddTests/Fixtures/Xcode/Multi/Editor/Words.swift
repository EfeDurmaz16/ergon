/// The number of words in a text.
func wordCount(of text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
