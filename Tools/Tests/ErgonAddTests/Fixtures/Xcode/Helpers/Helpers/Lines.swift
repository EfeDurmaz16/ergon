/// A count of the lines in a text.
func lineCount(of text: String) -> Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }
