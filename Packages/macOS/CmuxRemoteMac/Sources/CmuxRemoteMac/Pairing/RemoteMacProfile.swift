import Foundation

/// How a host Mac describes itself to a laptop that pairs with it.
///
/// The name comes from the other Mac, so it is cleaned both when a profile is
/// made and when one is decoded.
public struct RemoteMacProfile: Codable, Equatable, Sendable {
    /// The Mac's name, safe to show: at most 64 characters, and never empty.
    public let name: String
    /// The host app's device ID.
    public let deviceID: String
    /// The host app's instance tag, which tells apart two apps on one Mac.
    public let instanceTag: String

    /// Makes a profile and cleans its name.
    ///
    /// - Parameters:
    ///   - name: The Mac's name. Control, text direction, newline and invisible
    ///     characters are removed, except the joiners that emoji and some scripts
    ///     need. The rest is cut to 64 characters, and a name with nothing to see
    ///     becomes `Mac`.
    ///   - deviceID: The host app's device ID.
    ///   - instanceTag: The host app's instance tag.
    public init(name: String, deviceID: String, instanceTag: String) {
        self.name = Self.cleanedName(name)
        self.deviceID = deviceID
        self.instanceTag = instanceTag
    }

    /// Reads a profile and cleans its name.
    ///
    /// - Parameter decoder: The decoder to read from.
    /// - Throws: `DecodingError` when a field is missing or is not a string.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decode(String.self, forKey: .name),
            deviceID: try container.decode(String.self, forKey: .deviceID),
            instanceTag: try container.decode(String.self, forKey: .instanceTag)
        )
    }

    /// The rule for every name that another Mac sends. Cleaning a clean name changes nothing.
    static func cleanedName(_ name: String) -> String {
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
        let cut = String(String.UnicodeScalarView(kept.prefix(64))).trimmingCharacters(in: .whitespaces)
        let isVisible = cut.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
        }
        return isVisible ? cut : "Mac"
    }
}
