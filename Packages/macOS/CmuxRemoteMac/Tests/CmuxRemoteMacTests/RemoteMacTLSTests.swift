import CryptoKit
import Foundation
import Network
import Security
import Testing
@testable import CmuxRemoteMac

@Suite struct RemoteMacTLSTests {
    private let host = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
    private let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())

    @Test func pinnedKeysConnectWithTLS13() async throws {
        let hostTLS = RemoteMacTLS(identity: host)
        let laptopTLS = RemoteMacTLS(identity: laptop)
        let listener = try await GreetingHost(using: hostTLS.parameters { [laptop] in $0 == laptop.id })
        defer { listener.stop() }
        let parameters = try laptopTLS.parameters { [host] in $0 == host.id }
        #expect(laptopTLS.peerID(of: NWConnection(
            host: .ipv4(.loopback), port: listener.port, using: parameters
        )) == nil)

        let client = LoopbackConnection(to: listener.port, using: parameters)
        defer { client.close() }
        try await client.waitUntilReady()
        #expect(try await client.receive() == GreetingHost.greeting)
        let accepted = try await greeted(by: listener)
        defer { accepted.close() }

        #expect(laptopTLS.peerID(of: client.connection) == host.id)
        #expect(hostTLS.peerID(of: accepted.connection) == laptop.id)
        #expect(negotiatedVersion(of: client) == .TLSv13)
        #expect(negotiatedVersion(of: accepted) == .TLSv13)
    }

    @Test func twoConnectionsReportTheirOwnKeys() async throws {
        let otherLaptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
        let hostTLS = RemoteMacTLS(identity: host)
        let listener = try await GreetingHost(using: hostTLS.parameters { _ in true })
        defer { listener.stop() }

        // Both stay open while the host reads the keys. The laptop's port says which is which.
        var expected: [NWEndpoint: RemoteMacID] = [:]
        var reported: [NWEndpoint: RemoteMacID] = [:]
        var open: [LoopbackConnection] = []
        defer { open.forEach { $0.close() } }
        for identity in [laptop, otherLaptop] {
            let client = LoopbackConnection(
                to: listener.port,
                using: try RemoteMacTLS(identity: identity).parameters { [host] in $0 == host.id }
            )
            open.append(client)
            #expect(try await firstByte(on: client) == GreetingHost.greeting)
            expected[try #require(client.connection.currentPath?.localEndpoint)] = identity.id
        }
        for _ in 0..<2 {
            let accepted = try await greeted(by: listener)
            open.append(accepted)
            reported[accepted.connection.endpoint] = hostTLS.peerID(of: accepted.connection)
        }

        #expect(expected.count == 2)
        #expect(reported == expected)
    }

    @Test func onlyTheFirstCertificateCounts() async throws {
        let victimKey = P256.Signing.PrivateKey()
        let attacker = laptop
        let hostTLS = RemoteMacTLS(identity: host)
        let (asked, ask) = AsyncStream<RemoteMacID>.makeStream()
        let listener = try await GreetingHost(using: hostTLS.parameters {
            ask.yield($0)
            return true
        })
        defer { listener.stop() }

        // The attacker proves its own key and adds a certificate it only copied.
        let ownIdentity = try #require(sec_identity_copy_ref(try attacker.tlsIdentity())).takeRetainedValue()
        let copied = [try RemoteMacCertificate(privateKey: victimKey).certificate()]
        let client = LoopbackConnection(to: listener.port, using: plainParameters(
            identity: sec_identity_create_with_certificates(ownIdentity, copied as CFArray),
            version: .TLSv13
        ))
        defer { client.close() }
        #expect(try await firstByte(on: client) == GreetingHost.greeting)
        let accepted = try await greeted(by: listener)
        defer { accepted.close() }

        #expect(certificateIDs(from: accepted) == [attacker.id, RemoteMacID(publicKey: victimKey.publicKey)])
        #expect(hostTLS.peerID(of: accepted.connection) == attacker.id)
        ask.finish()
        #expect(await asked.reduce(into: []) { $0.append($1) } == [attacker.id])
    }

    @Test func laptopRefusesAnotherKey() async throws {
        let listener = try await GreetingHost(using: RemoteMacTLS(identity: host).parameters { _ in true })
        defer { listener.stop() }
        let (asked, ask) = AsyncStream<RemoteMacID>.makeStream()
        let laptopTLS = RemoteMacTLS(identity: laptop)
        let client = LoopbackConnection(to: listener.port, using: try laptopTLS.parameters {
            ask.yield($0)
            return false
        })
        defer { client.close() }

        await #expect(throws: LoopbackConnection.Ended.self) { try await firstByte(on: client) }
        try await expectRefusal(by: listener)
        #expect(laptopTLS.peerID(of: client.connection) == nil)
        ask.finish()
        #expect(await asked.reduce(into: []) { $0.append($1) } == [host.id])
    }

    @Test func hostRefusesAMissingCertificate() async throws {
        try await expectOnlyTheFirstConnects(
            plainParameters(identity: laptop.tlsIdentity(), version: .TLSv13),
            plainParameters(identity: nil, version: .TLSv13)
        )
    }

    @Test func hostRefusesTLS12() async throws {
        try await expectOnlyTheFirstConnects(
            plainParameters(identity: laptop.tlsIdentity(), version: .TLSv13),
            plainParameters(identity: laptop.tlsIdentity(), version: .TLSv12)
        )
    }

    @Test func everyConnectionChecksTheKeyAgain() async throws {
        let pairing = Pairing()
        let (asked, ask) = AsyncStream<RemoteMacID>.makeStream()
        let listener = try await GreetingHost(using: RemoteMacTLS(identity: host).parameters {
            ask.yield($0)
            return pairing.isPaired
        })
        defer { listener.stop() }
        // Shared by all four, because TLS could only resume a session across the same parameters.
        let parameters = try RemoteMacTLS(identity: laptop).parameters { [host] in $0 == host.id }

        for _ in 0..<3 {
            let client = LoopbackConnection(to: listener.port, using: parameters)
            #expect(try await firstByte(on: client) == GreetingHost.greeting)
            client.close()
            try await greeted(by: listener).close()
        }
        pairing.isPaired = false
        let fourth = LoopbackConnection(to: listener.port, using: parameters)
        defer { fourth.close() }
        await #expect(throws: LoopbackConnection.Ended.self) { try await firstByte(on: fourth) }
        try await expectRefusal(by: listener)

        ask.finish()
        #expect(await asked.reduce(into: []) { $0.append($1) } == Array(repeating: laptop.id, count: 4))
    }

    @Test func idIsStableAndParsesStrictly() throws {
        let key = P256.Signing.PrivateKey()
        let id = RemoteMacIdentity(privateKey: key).id
        #expect(id == RemoteMacID(publicKey: key.publicKey))
        #expect(id.bytes == Data(SHA256.hash(data: key.publicKey.derRepresentation)))
        #expect(RemoteMacID(hex: id.hex) == id)

        let digits = String(repeating: "0a", count: 32)
        #expect(RemoteMacID(hex: digits)?.bytes == Data(repeating: 0x0A, count: 32))
        for bad in [
            digits.uppercased(),
            String(digits.dropLast()),
            digits + "0",
            String(digits.dropLast()) + "g",
            // A fullwidth digit counts as a hex digit in Unicode.
            String(digits.dropLast()) + "\u{FF11}",
            "",
        ] {
            #expect(RemoteMacID(hex: bad) == nil)
        }
    }

    @Test func idIsStoredAsItsHexString() throws {
        #expect(try JSONEncoder().encode([laptop.id]) == Data(#"["\#(laptop.id.hex)"]"#.utf8))
        #expect(try JSONDecoder().decode([RemoteMacID].self, from: Data(#"["\#(laptop.id.hex)"]"#.utf8)) == [laptop.id])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([RemoteMacID].self, from: Data(#"["\#(laptop.id.hex.uppercased())"]"#.utf8))
        }
    }

    @Test func onlyP256CertificatesHaveAnID() throws {
        let key = P256.Signing.PrivateKey()
        let certificate = try RemoteMacCertificate(privateKey: key).certificate()
        #expect(RemoteMacID(certificate: certificate) == RemoteMacID(publicKey: key.publicKey))

        let p384 = try #require(Data(base64Encoded: Self.p384Certificate, options: .ignoreUnknownCharacters))
        let other = try #require(SecCertificateCreateWithData(nil, p384 as CFData))
        #expect(RemoteMacID(certificate: other) == nil)
    }

    /// A self-signed P-384 certificate from `openssl req -x509`, name `test`.
    private static let p384Certificate = """
        MIIBkTCCARegAwIBAgIUAswps8WiUxM8vMsf3Vae0oIIA2owCgYIKoZIzj0EAwIw
        DzENMAsGA1UEAwwEdGVzdDAgFw0yNjEyMjcxNjU4MTVaGA8yMTI2MTIwMzE2NTgx
        NVowDzENMAsGA1UEAwwEdGVzdDB2MBAGByqGSM49AgEGBSuBBAAiA2IABEgn1q71
        N2cqkfJYvd6CT4REQdWILXMOQXkO3Hq0r8j2/zlEMUwNqJGLnrOOF3wsSHpsook2
        aCfKTBS3tnarDtA75PJoyVIpKUjtC6kFqeG6CAh5xdRDSafUrhNACbMzf6MyMDAw
        HQYDVR0OBBYEFB1vCzDkLzVRLBnUGQpQfrrm+/vGMA8GA1UdEwEB/wQFMAMBAf8w
        CgYIKoZIzj0EAwIDaAAwZQIxANqjV2oY89VpP8W3fIbbxiLIxEOetCw0/rwNMsxJ
        AdpzChODY6PyYelmQry/Y/UlLAIwbjoFIqW6p5HxDlpanD0jGa6BTSGQeZuQLSWb
        BV1JCkFCSqMLTk9sRyuy0USHYT7o
        """

    /// TLS options written out here, so a test can leave out one thing the package always sets.
    private func plainParameters(
        identity: sec_identity_t?,
        version: tls_protocol_version_t
    ) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, version)
        sec_protocol_options_set_max_tls_protocol_version(options, version)
        if let identity { sec_protocol_options_set_local_identity(options, identity) }
        sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, .global())
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    private final class Pairing: Sendable {
        // Safe because the test writes it only between connections, when no handshake reads it.
        nonisolated(unsafe) var isPaired = true
    }

    /// The first set proves that the refusal of the second is about their one difference.
    private func expectOnlyTheFirstConnects(_ good: NWParameters, _ bad: NWParameters) async throws {
        let listener = try await GreetingHost(using: RemoteMacTLS(identity: host).parameters { _ in true })
        defer { listener.stop() }

        let first = LoopbackConnection(to: listener.port, using: good)
        defer { first.close() }
        #expect(try await firstByte(on: first) == GreetingHost.greeting)
        try await greeted(by: listener).close()

        let second = LoopbackConnection(to: listener.port, using: bad)
        defer { second.close() }
        await #expect(throws: LoopbackConnection.Ended.self) { try await firstByte(on: second) }
        try await expectRefusal(by: listener)
    }

    private func firstByte(on client: LoopbackConnection) async throws -> Data {
        // With TLS 1.3 a laptop can be ready before the host has checked its certificate.
        try await client.waitUntilReady()
        return try await client.receive()
    }

    private func greeted(by listener: GreetingHost) async throws -> LoopbackConnection {
        switch try await listener.nextOutcome() {
        case let .greeted(connection): return connection
        case let .refused(error): throw error
        }
    }

    private func expectRefusal(by listener: GreetingHost) async throws {
        switch try await listener.nextOutcome() {
        case .greeted: Issue.record("The host finished the handshake")
        case let .refused(error): #expect(error is LoopbackConnection.Ended)
        }
    }

    /// Every certificate the peer sent, in order.
    private func certificateIDs(from peer: LoopbackConnection) -> [RemoteMacID?] {
        guard let metadata = peer.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return [] }
        var ids: [RemoteMacID?] = []
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) {
            ids.append(RemoteMacID(certificate: sec_certificate_copy_ref($0).takeRetainedValue()))
        }
        return ids
    }

    private func negotiatedVersion(of peer: LoopbackConnection) -> tls_protocol_version_t? {
        let metadata = peer.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        return metadata.map { sec_protocol_metadata_get_negotiated_tls_protocol_version($0.securityProtocolMetadata) }
    }
}
