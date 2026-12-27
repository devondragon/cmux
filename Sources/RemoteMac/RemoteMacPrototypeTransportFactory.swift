#if DEBUG
import CMUXMobileCore
import CmuxMobileTransport
import Foundation
import Network

/// Fork: TLS with one shared key for the DMX-11 prototype. Both ends must hold
/// the key, so finishing the handshake proves the peer and encrypts the link.
struct RemoteMacPrototypeTransportFactory: CmxRouteAwareByteTransportFactory {
    let key: Data
    /// Asked at every dial, so a banned link can't come back through Retry or a refresh.
    var isAllowed: @Sendable () -> Bool = { true }

    var supportedKinds: [CmxAttachTransportKind] { [.tailscale, .debugLoopback] }

    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        guard isAllowed() else { throw RemoteMacPrototype.PrototypeError.disabledByPolicy }
        try route.validate()
        guard supportedKinds.contains(route.kind) else {
            throw CmxNetworkByteTransportError.unsupportedRouteKind(route.kind)
        }
        guard case let .hostPort(host, port) = route.endpoint,
              let endpointPort = NWEndpoint.Port(rawValue: UInt16(exactly: port) ?? 0) else {
            throw CmxNetworkByteTransportError.unsupportedEndpoint(route.endpoint)
        }
        // This initializer takes any connection that has not started yet.
        return CmxNetworkByteTransport(acceptedConnection: NWConnection(
            host: NWEndpoint.Host(host), port: endpointPort, using: parameters()
        ))
    }

    func makeTransport(for request: CmxByteTransportRequest) throws -> any CmxByteTransport {
        try makeTransport(for: request.route)
    }

    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let identity = Data("cmux-remote-mac-prototype".utf8)
        key.withUnsafeBytes { keyBytes in
            identity.withUnsafeBytes { identityBytes in
                sec_protocol_options_add_pre_shared_key(
                    options,
                    DispatchData(bytes: keyBytes) as __DispatchData,
                    DispatchData(bytes: identityBytes) as __DispatchData
                )
            }
        }
        // Network.framework supports shared keys only in TLS 1.2. This suite
        // has no forward secrecy; the paired-key step moves to TLS 1.3.
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notices a peer that slept or left the network without closing.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }
}
#endif
