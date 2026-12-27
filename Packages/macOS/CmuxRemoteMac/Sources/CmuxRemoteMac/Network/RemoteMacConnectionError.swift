/// Why a laptop couldn't connect to, pair with or unpair from a host.
///
/// ``isRetryable`` says whether trying again by itself makes sense.
public enum RemoteMacConnectionError: Error, Equatable, Sendable {
    /// The host proved its key and said that it doesn't have this Mac paired.
    case notPaired
    /// A Mac with another key answered at the address. It was sent nothing.
    case differentKey
    /// The code is wrong, expired or used, or someone is between the two Macs.
    case codeNotAccepted
    /// The host answered but can't accept anyone right now.
    case unavailable
    /// The two apps are too far apart in version to talk to each other.
    case unsupportedVersion
    /// An organization's policy forbids connecting.
    case blockedByPolicy
    /// The address is not on a local network or Tailscale.
    case addressNotAllowed
    /// The address leads back to this Mac.
    case thisMac
    /// Nothing answered, or the connection ended before the host's answer.
    case unreachable

    /// Whether to keep trying without asking the user.
    ///
    /// Only an answer that another attempt can't change stops the retries. An address that
    /// isn't allowed doesn't, because anyone who can answer a name lookup could cause it, and
    /// the next lookup may be right. ``codeNotAccepted`` and ``thisMac`` come only from
    /// pairing, which is never repeated by itself.
    public var isRetryable: Bool {
        switch self {
        case .addressNotAllowed, .unavailable, .unreachable: true
        case .notPaired, .differentKey, .unsupportedVersion, .blockedByPolicy, .codeNotAccepted, .thisMac: false
        }
    }
}
