import Foundation

extension String {
    /// The text with every character that could move the cursor, recolour or reorder
    /// the terminal shown as `\u{…}` instead of being sent to it.
    ///
    /// Use it on all text scm did not write itself: provider and server answers,
    /// on-chain text such as anchor URLs, downloaded documents and file contents.
    /// It covers the C0 and C1 control characters, DEL, line and paragraph
    /// separators, bidirectional controls and invisible characters. Joiners stay,
    /// because emoji and some scripts need them.
    ///
    /// - Parameter keepingNewlines: Keep line feeds, for text that is printed as a
    ///   block of its own. Leave it off for text on a labelled line, where a line
    ///   feed could imitate the lines that scm prints.
    public func displaySafe(keepingNewlines: Bool = false) -> String {
        guard unicodeScalars.contains(where: { Self.isUnsafeToDisplay($0) }) else { return self }
        var out = ""
        out.reserveCapacity(utf8.count + 16)
        for scalar in unicodeScalars {
            if keepingNewlines && scalar == "\n" {
                out.unicodeScalars.append(scalar)
            } else if Self.isUnsafeToDisplay(scalar) {
                out += "\\u{\(String(scalar.value, radix: 16))}"
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func isUnsafeToDisplay(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
            case 0x00...0x1F, 0x7F...0x9F:  // C0, DEL, C1
                return true
            case 0x00AD, 0x180E, 0x200B, 0x2060...0x2064, 0xFEFF:  // invisible
                return true
            case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x206F:  // bidirectional controls
                return true
            case 0x2028, 0x2029:  // line and paragraph separators
                return true
            case 0xE0000...0xE007F:  // tag characters
                return true
            default:
                return false
        }
    }
}

/// The message of an error, safe to print. Errors often quote what a server sent.
func displaySafe(_ error: any Error) -> String {
    let text = (error as? any LocalizedError)?.errorDescription ?? "\(error)"
    // Tools write errors of several lines. Later lines are indented, so that none looks like
    // a line that scm prints.
    return text.split(separator: "\n", omittingEmptySubsequences: true)
        .map { String($0).displaySafe() }
        .joined(separator: "\n    ")
}
