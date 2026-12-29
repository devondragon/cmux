import Foundation

/// The host's answer when the Pair sheet asks for a code.
public enum RemoteMacsPairingOffer: Equatable, Sendable {
    /// A code that works once, until the date.
    case code(RemoteMacsPairingCode, expires: Date)
    /// There is no code. The text tells the user why.
    case unavailable(String)
}
