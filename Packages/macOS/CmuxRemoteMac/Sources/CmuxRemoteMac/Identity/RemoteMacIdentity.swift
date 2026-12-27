import CryptoKit
import Foundation
import Security

/// This Mac's key pair for pairing, and the identity other Macs know it by.
///
/// The private key can't be read back. It is used only to sign the certificate and
/// to prove this Mac during TLS.
public struct RemoteMacIdentity: Sendable {
    /// What macOS refused to use.
    enum Failure: Error, Equatable {
        /// The certificate is not valid DER.
        case certificateRefused
        /// The private key could not be loaded. Holds only the error's code.
        case keyRefused(code: Int?)
        /// The certificate is for another key.
        case certificateDoesNotMatchKey
        /// The pair could not be handed to TLS.
        case tlsIdentityRefused
    }

    private let privateKey: P256.Signing.PrivateKey

    /// Wraps an existing key.
    ///
    /// - Parameter privateKey: The key that proves this Mac to others.
    public init(privateKey: P256.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    /// The identity that a paired Mac stores and checks.
    public var id: RemoteMacID {
        RemoteMacID(publicKey: privateKey.publicKey)
    }

    /// The key with a self-signed certificate, for TLS. Both exist only in memory.
    func tlsIdentity() throws -> sec_identity_t {
        let certificate = try RemoteMacCertificate(privateKey: privateKey).certificate()
        let attributes = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(
            privateKey.x963Representation as CFData,
            attributes as CFDictionary,
            &error
        ) else {
            throw Failure.keyRefused(code: error.map { CFErrorGetCode($0.takeRetainedValue()) })
        }
        guard let pair = SecIdentityCreate(nil, certificate, key) else { throw Failure.certificateDoesNotMatchKey }
        guard let identity = sec_identity_create(pair) else { throw Failure.tlsIdentityRefused }
        return identity
    }
}
