public import Foundation

/// The keychain item that holds this Mac's private key.
///
/// ``RemoteMacKeyStore`` uses it. The app passes a ``LoginKeychain``, and tests pass
/// one that keeps the item in memory.
public protocol RemoteMacKeychain: Sendable {
    /// Reads the saved key.
    ///
    /// - Returns: The saved bytes, or nil when the keychain says there is no item. An
    ///   unreadable keychain file can look the same way.
    /// - Throws: ``RemoteMacKeyError`` for every failure the keychain reports, such as
    ///   being locked, so that a reported failure is not taken for a missing key.
    func read() throws -> Data?

    /// Saves a key without replacing one that is already there.
    ///
    /// - Parameter key: The bytes to save.
    /// - Throws: ``RemoteMacKeyError/duplicate`` when an item exists, or
    ///   ``RemoteMacKeyError/unavailable(_:)`` when the keychain refuses.
    func add(_ key: Data) throws
}
