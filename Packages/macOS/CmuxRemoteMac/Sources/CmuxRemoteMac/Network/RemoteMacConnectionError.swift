/// Why a laptop couldn't connect to, pair with or unpair from a host.
///
/// Trying again can help only with ``unavailable`` and ``unreachable``.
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
}
