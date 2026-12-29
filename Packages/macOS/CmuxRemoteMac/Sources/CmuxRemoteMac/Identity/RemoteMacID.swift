import CryptoKit
import Foundation
import Security

/// A Mac's identity for pairing: the SHA-256 of its public key.
///
/// Two values are equal only when they name the same key. The value is stored as
/// its hex string.
public struct RemoteMacID: Hashable, Codable, Sendable {
    /// The hash as 64 lowercase hex digits.
    public let hex: String

    /// Reads an identity that ``hex`` produced.
    ///
    /// - Parameter hex: Exactly 64 lowercase hex digits. Anything else gives nil.
    public init?(hex: String) {
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        let letters = UInt8(ascii: "a")...UInt8(ascii: "f")
        guard hex.utf8.count == 64,
              hex.utf8.allSatisfy({ digits.contains($0) || letters.contains($0) }) else { return nil }
        self.hex = hex
    }

    /// Makes the identity of a public key.
    ///
    /// - Parameter publicKey: The key to hash, in its DER form.
    public init(publicKey: P256.Signing.PublicKey) {
        hex = SHA256.hash(data: publicKey.derRepresentation)
            .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
            .joined()
    }

    /// Makes the identity of the key in a certificate, or nil when that key is not P-256.
    init?(certificate: SecCertificate) {
        // The CryptoKit initializer accepts only a valid point on the P-256 curve.
        guard let key = SecCertificateCopyKey(certificate),
              let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let publicKey = try? P256.Signing.PublicKey(x963Representation: bytes) else { return nil }
        self.init(publicKey: publicKey)
    }

    /// Makes the identity of the key that the other side of a TLS connection presents.
    ///
    /// Only the first certificate counts. It is the peer's own, the one whose key TLS
    /// checks. A peer can add any others it likes, including copies of someone else's.
    init?(peerIn metadata: sec_protocol_metadata_t) {
        var certificates: [SecCertificate] = []
        sec_protocol_metadata_access_peer_certificate_chain(metadata) {
            certificates.append(sec_certificate_copy_ref($0).takeRetainedValue())
        }
        guard let own = certificates.first else { return nil }
        self.init(certificate: own)
    }

    /// Reads the hex string.
    ///
    /// - Parameter decoder: The decoder to read from.
    /// - Throws: `DecodingError` when the string is not 64 lowercase hex digits.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let id = RemoteMacID(hex: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected 64 lowercase hex digits"
            )
        }
        self = id
    }

    /// Writes the hex string.
    ///
    /// - Parameter encoder: The encoder to write to.
    /// - Throws: Any error from the encoder.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    /// The 32 bytes of the hash.
    public var bytes: Data {
        let digits = Array(hex.utf8)
        return Data(stride(from: 0, to: digits.count, by: 2).map {
            nibble(digits[$0]) << 4 | nibble(digits[$0 + 1])
        })
    }

    /// The value of one digit that ``init(hex:)`` already checked.
    private func nibble(_ digit: UInt8) -> UInt8 {
        digit <= UInt8(ascii: "9") ? digit - UInt8(ascii: "0") : digit - UInt8(ascii: "a") + 10
    }
}
