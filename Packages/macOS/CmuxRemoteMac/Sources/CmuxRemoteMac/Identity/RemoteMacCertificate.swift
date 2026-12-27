import CryptoKit
import Foundation
import Security

/// The self-signed certificate that carries a Mac's public key through TLS.
///
/// TLS needs a certificate, but only its key matters. Both Macs ignore the name
/// and the dates, which are the same on every Mac.
struct RemoteMacCertificate {
    let privateKey: P256.Signing.PrivateKey

    /// Builds and signs a new certificate in memory.
    func certificate() throws -> SecCertificate {
        guard let certificate = SecCertificateCreateWithData(nil, try derRepresentation() as CFData) else {
            throw RemoteMacIdentity.Failure.certificateRefused
        }
        return certificate
    }

    /// The certificate as X.509 version 3 DER (RFC 5280, section 4.1).
    private func derRepresentation() throws -> Data {
        let ecdsaWithSHA256 = element(
            .sequence,
            element(.objectIdentifier, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        )
        let commonName = element(.objectIdentifier, Data([0x55, 0x04, 0x03])) + element(.utf8String, Data("dmux".utf8))
        let name = element(.sequence, element(.set, element(.sequence, commonName)))
        let version3 = element(.explicitVersion, element(.integer, Data([2])))
        let serial = element(.integer, Data([1]))
        // RFC 5280 wants UTCTime up to 2049, and this exact end date for "never expires".
        let validity = element(
            .sequence,
            element(.utcTime, Data("260101000000Z".utf8)) + element(.generalizedTime, Data("99991231235959Z".utf8))
        )
        // CryptoKit's DER form of a public key is the SubjectPublicKeyInfo.
        let body = element(
            .sequence,
            version3 + serial + ecdsaWithSHA256 + name + validity + name + privateKey.publicKey.derRepresentation
        )
        let signature = try privateKey.signature(for: body).derRepresentation
        // The zero says that no bits of the last byte are unused.
        return element(.sequence, body + ecdsaWithSHA256 + element(.bitString, Data([0]) + signature))
    }

    private enum Tag: UInt8 {
        case integer = 0x02
        case bitString = 0x03
        case objectIdentifier = 0x06
        case utf8String = 0x0C
        case utcTime = 0x17
        case generalizedTime = 0x18
        case sequence = 0x30
        case set = 0x31
        case explicitVersion = 0xA0
    }

    /// One DER element: tag, length, content.
    private func element(_ tag: Tag, _ content: Data) -> Data {
        var length = Data()
        if content.count < 0x80 {
            length.append(UInt8(content.count))
        } else {
            // From 128 bytes on, the first byte counts the length bytes that follow.
            var bytes = Data()
            var rest = content.count
            while rest > 0 {
                bytes.insert(UInt8(rest & 0xFF), at: 0)
                rest >>= 8
            }
            length.append(0x80 | UInt8(bytes.count))
            length.append(bytes)
        }
        return Data([tag.rawValue]) + length + content
    }
}
