/// Words for a POSIX shell line that a person reads or pastes. Ergon runs its own commands with an
/// argument list, never through a shell; these only decide how a line is shown.
public enum ShellWord {
    /// `text` is safe as a bare shell word: not empty, and every Unicode scalar is an ASCII letter
    /// or digit, or one of `also`. Scalars, not Characters: a Character groups several scalars
    /// (U+0D4E joins the next one), and `Character.isLetter` looks at the first scalar only, so a
    /// Character test passes "\u{0D4E};" as one letter.
    public static func isBare(_ text: String, also: String) -> Bool {
        let extra = Set(also.unicodeScalars)
        return !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.isASCII && (("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || extra.contains($0))
        }
    }

    /// `text` single-quoted, each `'` closed, escaped and reopened. Inside single quotes the shell
    /// expands nothing.
    public static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `text` as it is when it is a bare word (see `isBare`), else quoted.
    public static func shown(_ text: String, also: String) -> String {
        isBare(text, also: also) ? text : quoted(text)
    }
}
