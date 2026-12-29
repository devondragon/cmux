import CryptoKit
import Dispatch
import Foundation

/// Gives out this Mac's identity, and makes its private key the first time.
///
/// A key is made only when the keychain says there is none. A locked or refusing
/// keychain and a damaged item are reported, and the saved item is never replaced.
public actor RemoteMacKeyStore {
    private let keychain: any RemoteMacKeychain
    /// A keychain call blocks its thread, for hours while macOS shows a prompt. Swift's concurrency pool
    /// has one thread per core and doesn't replace a blocked one, and a Dispatch queue gets its own.
    private let queue = DispatchSerialQueue(label: "com.devondragon.dmux.remote-mac-key", qos: .userInitiated)
    private var cached: RemoteMacIdentity?

    /// Runs everything here on a queue of its own, one call after another.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Uses one keychain item.
    ///
    /// - Parameter keychain: Where the private key is saved.
    public init(keychain: any RemoteMacKeychain) {
        self.keychain = keychain
    }

    /// Returns this Mac's identity.
    ///
    /// The keychain is read until the first success. A failure is not remembered, so
    /// a later call tries again.
    ///
    /// The call can wait for as long as macOS shows a keychain prompt, and it holds the
    /// store until the prompt is answered. A caller must not treat a slow call as a
    /// failure.
    ///
    /// - Returns: The identity of the saved key, or of a new key that was just saved.
    /// - Throws: ``RemoteMacKeyError`` when the key can't be read or saved.
    public func identity() throws -> RemoteMacIdentity {
        if let cached { return cached }
        let identity = RemoteMacIdentity(privateKey: try savedKey() ?? newKey())
        cached = identity
        return identity
    }

    /// The key in the keychain, or nil when there is no item.
    private func savedKey() throws -> P256.Signing.PrivateKey? {
        guard let bytes = try keychain.read() else { return nil }
        // The CryptoKit error is dropped so nothing about the bytes leaves this type.
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: bytes) else {
            throw RemoteMacKeyError.damaged
        }
        return key
    }

    /// Saves a new key, or takes the one another process saved first.
    private func newKey() throws -> P256.Signing.PrivateKey {
        let key = P256.Signing.PrivateKey()
        do {
            try keychain.add(key.rawRepresentation)
        } catch RemoteMacKeyError.duplicate {
            guard let winner = try savedKey() else { throw RemoteMacKeyError.duplicate }
            return winner
        }
        return key
    }
}
