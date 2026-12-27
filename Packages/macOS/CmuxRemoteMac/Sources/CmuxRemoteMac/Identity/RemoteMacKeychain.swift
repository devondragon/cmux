public import Foundation

/// The keychain item that holds this Mac's private key.
///
/// ``RemoteMacKeyStore`` uses it. The app passes a ``LoginKeychain``, and tests pass
/// one that keeps the item in memory.
public protocol RemoteMacKeychain: Sendable {
    /// Reads the saved key.
    ///
    /// - Returns: The saved bytes, or nil only when the keychain says there is no item.
    /// - Throws: ``RemoteMacKeyError`` for every other failure, so that a locked
    ///   keychain is never taken for a missing key.
    func read() throws -> Data?

    /// Saves a key without replacing one that is already there.
    ///
    /// - Parameter key: The bytes to save.
    /// - Throws: ``RemoteMacKeyError/duplicate`` when an item exists, or
    ///   ``RemoteMacKeyError/unavailable(_:)`` when the keychain refuses.
    func add(_ key: Data) throws
}
