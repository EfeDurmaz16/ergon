import Foundation

/// Text for the approval prompt, with every character that can hide or reorder what the user reads
/// shown as a visible `\u{...}` escape.
///
/// Arguments come from the AI client. A right-to-left override, a zero-width space or another
/// invisible format or control character can make the prompt show something other than what will
/// run, so the prompt never renders one. Newlines and tabs stay as they are.
public enum PreviewText {
    /// `text` with every invisible or reordering character written as a visible `\u{...}` escape.
    public static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\t" || !hides(scalar) {
                out.append(scalar)
            } else {
                out.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
            }
        }
        return String(out)
    }

    private static func hides(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse:
            return true
        default:
            // Variation selectors and fillers render as nothing but are not format characters.
            return scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}
