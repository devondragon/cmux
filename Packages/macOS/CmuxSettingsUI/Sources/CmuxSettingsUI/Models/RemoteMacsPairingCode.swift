import Foundation

/// A one-time pairing code as the user reads it.
///
/// Whoever has the code can pair, and then run commands on this Mac. So printing, dumping or
/// logging one shows no characters. Only ``text`` and ``spoken`` do.
public struct RemoteMacsPairingCode: Equatable, Sendable {
    /// The code to show and copy, such as `K7QX-92MD-4HTP-W3RC`. Never log it.
    public let text: String

    /// Wraps a code that the host made.
    ///
    /// - Parameter text: The code with its hyphens.
    public init(_ text: String) {
        self.text = text
    }

    /// The code for VoiceOver, which would otherwise read the groups as words. Never log it.
    var spoken: String {
        text.filter { $0 != "-" }.map(String.init).joined(separator: ", ")
    }
}

extension RemoteMacsPairingCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Fixed text without the code.
    public var description: String { "RemoteMacsPairingCode(hidden)" }

    /// Fixed text without the code.
    public var debugDescription: String { description }

    /// A mirror without children, so that `dump` can't show the code.
    public var customMirror: Mirror { Mirror(self, children: []) }
}
