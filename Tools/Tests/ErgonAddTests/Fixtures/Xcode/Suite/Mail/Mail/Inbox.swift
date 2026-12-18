/// How many of the subjects start with "Re:".
func replies(in subjects: [String]) -> Int { subjects.filter { $0.hasPrefix("Re:") }.count }
