import Foundation

/// The rule for names that another Mac sends, before they are shown.
///
/// A name can hold characters that can't be seen, that change the direction of the text around it, or
/// that make two different names look the same. It can also have any length.
///
/// ```swift
/// RemoteMacNameCleaner.workspaces.clean("docs\u{202E}\n") // "docs"
/// ```
///
/// Clean names only to show them. Two different names can have the same clean form, so use the
/// received IDs to match or open something.
public struct RemoteMacNameCleaner: Sendable {
    /// For the names of Macs and for instance tags: at most 64 characters.
    static let macs = RemoteMacNameCleaner(limit: 64)
    /// For the names of workspaces and their groups: at most 256 characters, because they can hold a
    /// path or a command.
    public static let workspaces = RemoteMacNameCleaner(limit: 256)

    /// The most Unicode scalars that a clean name has.
    public let limit: Int

    /// Makes a rule with its own limit.
    ///
    /// - Parameter limit: The most Unicode scalars to keep, which must not be negative. Scalars are
    ///   counted because one `Character` can hold any number of accents.
    public init(limit: Int) {
        self.limit = limit
    }

    /// Removes what can't be seen and cuts the rest. Cleaning a clean name changes nothing.
    ///
    /// Control, text direction, newline and invisible characters are removed, except the joiners that
    /// emoji and some scripts need. So are spaces at both ends.
    ///
    /// - Parameter name: The name as received.
    /// - Returns: The name to show, or an empty text when there is nothing to see.
    public func clean(_ name: String) -> String {
        let kept = name.unicodeScalars.filter { scalar in
            // Emoji and some scripts need the two zero-width joiners. Any other hidden
            // character could make two different names look the same.
            if scalar == "\u{200C}" || scalar == "\u{200D}" { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return !scalar.properties.isDefaultIgnorableCodePoint
            }
        }
        // Counts Unicode scalars, because one Character can hold any number of accents.
        let cut = String(String.UnicodeScalarView(kept.prefix(limit))).trimmingCharacters(in: .whitespaces)
        let isVisible = cut.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
        }
        return isVisible ? cut : ""
    }
}
