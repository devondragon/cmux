import Foundation

/// How a host Mac describes itself to a laptop that pairs with it.
///
/// All of it is the host's own claim. What identifies a host is its key, see ``PairedHost/id``.
/// The texts are cleaned both when a profile is made and when one is decoded.
public struct RemoteMacProfile: Codable, Equatable, Sendable {
    /// The Mac's name, safe to show: at most 64 characters, and never empty.
    public let name: String
    /// The host app's instance tag, which tells apart two apps on one Mac: at most 64 characters.
    ///
    /// It is empty only in a profile that this Mac made for a host it knows nothing about yet.
    public let instanceTag: String

    /// Makes a profile and cleans its texts.
    ///
    /// - Parameters:
    ///   - name: The Mac's name. Control, text direction, newline and invisible
    ///     characters are removed, except the joiners that emoji and some scripts
    ///     need. The rest is cut to 64 characters, and a name with nothing to see
    ///     becomes `Mac`.
    ///   - instanceTag: The host app's instance tag, or an empty text when it isn't known. It is
    ///     cleaned and cut like the name.
    public init(name: String, instanceTag: String) {
        self.name = Self.cleanedName(name)
        self.instanceTag = Self.cleaned(instanceTag)
    }

    /// Reads a profile and cleans its texts.
    ///
    /// - Parameter decoder: The decoder to read from.
    /// - Throws: `DecodingError` when a field is missing or is not a string, or when the tag is
    ///   empty. Every app has one, and a host without one could never be connected to.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decode(String.self, forKey: .name),
            instanceTag: try container.decode(String.self, forKey: .instanceTag)
        )
        guard !instanceTag.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .instanceTag, in: container, debugDescription: "The instance tag is empty."
            )
        }
    }

    /// The rule for every name that another Mac sends. Cleaning a clean name changes nothing.
    static func cleanedName(_ name: String) -> String {
        let cleaned = cleaned(name)
        return cleaned.isEmpty ? "Mac" : cleaned
    }

    /// Removes what can't be seen and cuts the rest. Empty when there is nothing to see.
    private static func cleaned(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { scalar in
            // Emoji and some scripts need the two zero-width joiners. Any other hidden
            // character could make two different names look the same.
            if scalar == "\u{200C}" || scalar == "\u{200D}" { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return !scalar.properties.isDefaultIgnorableCodePoint
            }
        }
        // Counts Unicode scalars, because one Character can hold any number of accents.
        let cut = String(String.UnicodeScalarView(kept.prefix(64))).trimmingCharacters(in: .whitespaces)
        let isVisible = cut.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
        }
        return isVisible ? cut : ""
    }
}
