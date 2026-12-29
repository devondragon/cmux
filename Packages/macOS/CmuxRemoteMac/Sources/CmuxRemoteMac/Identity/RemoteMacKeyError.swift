public import Security

/// Why this Mac's private key can't be used.
///
/// No case carries the key or any part of it.
public enum RemoteMacKeyError: Error, Equatable {
    /// The keychain is locked or refused access. The value is the status it gave.
    case unavailable(OSStatus)
    /// The saved item is not a private key. It is left as it is, because a new key
    /// would break every pairing.
    case damaged
    /// An item already exists, so nothing was saved.
    case duplicate
}
