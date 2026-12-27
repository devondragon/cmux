import Foundation
import Network
import Security

/// TLS between two Macs that know each other by public key.
///
/// Both sides present a certificate and prove that they hold its key. No
/// certificate authority, name or date is involved. TLS 1.3 is the only version,
/// and sessions can't be resumed, so every connection proves both keys again.
///
/// ```swift
/// let tls = RemoteMacTLS(identity: laptop)
/// let parameters = try tls.parameters { $0 == host.id }
/// let connection = NWConnection(host: address, port: port, using: parameters)
/// ```
public struct RemoteMacTLS: Sendable {
    private let identity: RemoteMacIdentity

    /// Makes TLS settings for one Mac.
    ///
    /// - Parameter identity: The key this Mac proves to its peers.
    public init(identity: RemoteMacIdentity) {
        self.identity = identity
    }

    /// Makes parameters for a listener or for outgoing connections.
    ///
    /// A peer without a certificate, or with a key that is not P-256, is refused
    /// before `accepts` is asked.
    ///
    /// - Parameter accepts: Decides on the peer's key during the handshake. It runs
    ///   once per connection on a private queue and must not block. TLS confirms
    ///   that the peer holds the key separately, so an ID seen here is only a claim
    ///   until the connection is ready.
    /// - Returns: TCP parameters with TLS 1.3.
    /// - Throws: An error when macOS refuses this Mac's key or certificate.
    public func parameters(accepts: @escaping @Sendable (RemoteMacID) -> Bool) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_local_identity(options, try identity.tlsIdentity())
        sec_protocol_options_set_peer_authentication_required(options, true)
        // A resumed session would skip the key check. Early data needs resumption, so it is off too.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            guard let id = chain?.first.flatMap(RemoteMacID.init(certificate:)) else { return complete(false) }
            complete(accepts(id))
        }, DispatchQueue(label: "com.devondragon.dmux.remote-mac.tls"))

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notices a peer that slept or left the network without closing.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// The identity that the peer of a connection proved.
    ///
    /// - Parameter connection: A connection made with ``parameters(accepts:)``.
    /// - Returns: The peer's identity, or nil unless the connection is `.ready`.
    public func peerID(of connection: NWConnection) -> RemoteMacID? {
        guard connection.state == .ready,
              let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        var certificates: [SecCertificate] = []
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) {
            certificates.append(sec_certificate_copy_ref($0).takeRetainedValue())
        }
        // The first certificate is the peer's own, the one whose key TLS checked.
        return certificates.first.flatMap(RemoteMacID.init(certificate:))
    }
}
