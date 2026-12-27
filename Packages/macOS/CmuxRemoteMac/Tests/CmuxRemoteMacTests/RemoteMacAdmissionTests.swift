import CMUXMobileCore
import CryptoKit
import Foundation
import Network
import Testing
@testable import CmuxRemoteMac

/// Who gets into a host, over real connections on 127.0.0.1.
@Suite struct RemoteMacAdmissionTests {
    private let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
    private let rpc = Data("an RPC request".utf8)

    // MARK: Pairing

    @Test func pairThenConnect() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        let news = FirstValue(stream: await host.listener.paired())
        let code = await host.offers.start()

        let paired = try await pair(laptop, at: host.address(at: port), code: code, name: "Air\u{202E}")
        #expect(paired.id == host.identity.id)
        #expect(paired.profile == AdmissionHost.profile)
        #expect(paired.address == host.address(at: port))
        let saved = try #require(try await host.store.laptop(laptop.id))
        #expect(saved.name == "Air")
        #expect(try await news.next() == saved)

        let transport = dialer(laptop).transport(to: paired)
        try await connect(transport)
        #expect(try await echo(rpc, over: transport) == rpc)
        // The limit on handshakes must not end a connection that was let in.
        host.clock.advance(by: .seconds(60))
        #expect(try await echo(rpc, over: transport) == rpc)
        await transport.close()
        #expect(await host.served() == [laptop.id])
        await host.tearDown()
    }

    enum BadCode: CaseIterable { case wrong, expired, used, canceled, neverStarted }

    @Test(arguments: BadCode.allCases)
    func wrongExpiredUsedAndCanceledCodesLookTheSame(kind: BadCode) async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        var code = PairingCode()
        switch kind {
        case .wrong:
            _ = await host.offers.start()
        case .expired:
            code = await host.offers.start()
            host.clock.advance(by: .seconds(600))
        case .used:
            code = await host.offers.start()
            let other = RemoteMacID(publicKey: P256.Signing.PrivateKey().publicKey)
            let proof = code.proof(.laptop, host: host.identity.id, laptop: other)
            #expect(await host.offers.redeem(proof, host: host.identity.id, laptop: other) != nil)
        case .canceled:
            code = await host.offers.start()
            await host.offers.cancel()
        case .neverStarted:
            break
        }

        await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
            try await pair(laptop, at: host.address(at: port), code: code)
        }
        #expect(try await host.store.pairings() == PairedMacs())
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    @Test func aWrongCodeDoesNotCancelTheRightOne() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        let code = await host.offers.start()
        await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
            try await pair(laptop, at: host.address(at: port), code: PairingCode())
        }
        #expect(try await pair(laptop, at: host.address(at: port), code: code).id == host.identity.id)
        await host.tearDown()
    }

    @Test func relayBetweenTheMacsCannotPair() async throws {
        let host = AdmissionHost()
        let relay = try await Relay(to: try await host.start())
        let code = await host.offers.start()

        await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
            try await pair(laptop, at: host.address(at: relay.port), code: code)
        }
        // The proof did reach the host, which refused it.
        #expect(try await FirstValue(stream: relay.forwarded).next() > 0)
        #expect(try await host.store.pairings() == PairedMacs())
        relay.stop()
        await host.tearDown()
    }

    /// The second fake host sends the laptop's own proof back.
    @Test(arguments: [false, true])
    func hostThatDoesNotKnowTheCodeIsNotSaved(reflectsTheProof: Bool) async throws {
        let fake = try await AnsweringHost { purpose, _ in
            guard case let .pair(proof, _) = purpose else { return nil }
            let answer = reflectsTheProof ? proof : Data(repeating: 0, count: 32)
            return .paired(proof: answer, profile: AdmissionHost.profile)
        }
        await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
            try await pair(laptop, at: fake.address, code: PairingCode())
        }
        fake.stop()
    }

    enum LateChange: CaseIterable { case stop, stopAndStart, policy }

    /// Once the code is used up, only the listener can still stop the pairing.
    @Test(arguments: LateChange.allCases)
    func nothingIsSavedWhenAccessEndsAfterTheCodeWasUsed(change: LateChange) async throws {
        let policy = Switch()
        let host = AdmissionHost(isAllowed: { policy.ask() })
        let port = try await host.start()
        let code = await host.offers.start()
        let listener = host.listener
        await host.afterRedeem.set {
            switch change {
            case .stop:
                await listener.stop()
            case .stopAndStart:
                await listener.stop()
                await listener.start(port: 0)
            case .policy:
                policy.turnOff()
            }
        }

        // The connection closes without an answer.
        await #expect(throws: RemoteMacConnectionError.unreachable) {
            try await pair(laptop, at: host.address(at: port), code: code)
        }
        #expect(try await host.store.pairings() == PairedMacs())
        await host.tearDown()
    }

    @Test func cannotPairWithItself() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        let code = await host.offers.start()
        await #expect(throws: RemoteMacConnectionError.thisMac) {
            try await pair(host.identity, at: host.address(at: port), code: code)
        }
        #expect(try await host.store.pairings() == PairedMacs())
        await host.tearDown()
    }

    // MARK: Connecting

    @Test(arguments: [false, true])
    func unpairedKeyOnlyGetsNotPaired(codeIsShowing: Bool) async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        // Someone else is paired, so the list is not just empty.
        try await host.admit(RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()))
        if codeIsShowing { _ = await host.offers.start() }

        await #expect(throws: RemoteMacConnectionError.notPaired) {
            try await connect(dialer(laptop).transport(to: host.paired(at: port)))
        }

        // A client that ignores the protocol and sends a request with its first message.
        let raw = try await rawConnection(laptop, to: port)
        let coder = RemoteMacFrameCoder()
        try await raw.send(try coder.frame(RemoteMacHello(purpose: .connect)) + rpc)
        #expect(try await everything(from: raw) == coder.frame(RemoteMacAnswer.notPaired))
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    @Test func bytesSentWithTheFirstMessageAreServedAfterTheAnswer() async throws {
        let greeting = Data("served".utf8)
        let host = AdmissionHost(greeting: greeting)
        let port = try await host.start()
        try await host.admit(laptop)

        let raw = try await rawConnection(laptop, to: port)
        defer { raw.close() }
        let coder = RemoteMacFrameCoder()
        try await raw.send(try coder.frame(RemoteMacHello(purpose: .connect)) + rpc)
        let expected = try coder.frame(RemoteMacAnswer.accepted) + greeting + rpc
        var received = Data()
        while received.count < expected.count { received += try await raw.receive() }
        #expect(received == expected)
        await host.tearDown()
    }

    /// The host may send right after its answer, and both can arrive together.
    @Test func laptopGetsWhatTheHostSendsFirst() async throws {
        let greeting = Data("served".utf8)
        let host = AdmissionHost(greeting: greeting)
        let port = try await host.start()
        try await host.admit(laptop)
        let transport = dialer(laptop).transport(to: host.paired(at: port))
        try await connect(transport)
        #expect(try await Deadline().run { try await transport.receive() } == greeting)
        #expect(try await echo(rpc, over: transport) == rpc)
        await transport.close()
        await host.tearDown()
    }

    @Test func removedLaptopIsRefusedOnItsNextConnection() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let dialer = dialer(laptop)
        for _ in 0..<3 {
            let transport = dialer.transport(to: host.paired(at: port))
            try await connect(transport)
            #expect(try await echo(rpc, over: transport) == rpc)
            await transport.close()
        }
        try await host.store.removeLaptop(laptop.id)
        await #expect(throws: RemoteMacConnectionError.notPaired) {
            try await connect(dialer.transport(to: host.paired(at: port)))
        }
        #expect(await host.served() == [laptop.id, laptop.id, laptop.id])
        await host.tearDown()
    }

    @Test func anotherKeyAtTheAddress() async throws {
        let other = try await AnsweringHost { _, _ in .accepted }
        let expected = RemoteMacID(publicKey: P256.Signing.PrivateKey().publicKey)
        let host = PairedHost(id: expected, profile: AdmissionHost.profile, address: other.address, pairedAt: .now)
        await #expect(throws: RemoteMacConnectionError.differentKey) {
            try await connect(dialer(laptop).transport(to: host))
        }
        await #expect(throws: RemoteMacConnectionError.differentKey) {
            try await Deadline().run { [laptop] in try await dialer(laptop).unpair(from: host) }
        }

        // The same host does record a message from a laptop that expects its key.
        try await connect(dialer(laptop).transport(to: other.paired))
        other.stop()
        #expect(await other.purposes.reduce(into: []) { $0.append($1) } == [.connect])
    }

    // MARK: Unpairing

    @Test func unpairRemovesOnlyTheSender() async throws {
        let second = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
        let host = AdmissionHost()
        let port = try await host.start()
        let removed = await host.listener.removed()
        try await host.admit(laptop)
        try await host.admit(second)

        try await unpair(laptop, from: host.paired(at: port))
        #expect(try await FirstValue(stream: removed).next() == laptop.id)
        #expect(try await host.store.pairings().laptops.map(\.id) == [second.id])
        // The host no longer lists this laptop, which is all that it asks for.
        try await unpair(laptop, from: host.paired(at: port))

        await #expect(throws: RemoteMacConnectionError.notPaired) {
            try await connect(dialer(laptop).transport(to: host.paired(at: port)))
        }
        let transport = dialer(second).transport(to: host.paired(at: port))
        try await connect(transport)
        await transport.close()
        await host.tearDown()
    }

    /// Access ends even though the file still lists the laptop, so the app has to hear about it.
    @Test func unpairThatCannotBeSavedIsReported() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        let removed = await host.listener.removed()
        try await host.admit(laptop)
        let folder = host.fileURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

        await #expect(throws: RemoteMacConnectionError.unavailable) {
            try await unpair(laptop, from: host.paired(at: port))
        }
        #expect(try await FirstValue(stream: removed).next() == laptop.id)
        await #expect(throws: RemoteMacConnectionError.notPaired) {
            try await connect(dialer(laptop).transport(to: host.paired(at: port)))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await host.tearDown()
    }

    // MARK: Refusals

    @Test func silentPeersCannotFillTheListener() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let first = LoopbackConnection(to: port, using: .tcp)
        // This one finishes TLS and then says nothing.
        let second = try await rawConnection(laptop, to: port)
        try await waitForSleepers(2, on: host.clock)

        // The clock stands still, so only the limit can close the third.
        try await expectClosedWithoutAByte(LoopbackConnection(to: port, using: .tcp))
        try await expectClosedDuringTLS(laptop, at: port)

        host.clock.advance(by: .seconds(5))
        try await expectClosedWithoutAByte(first)
        await #expect(throws: LoopbackConnection.Ended.self) { try await second.receive() }
        let transport = dialer(laptop).transport(to: host.paired(at: port))
        try await connect(transport)
        #expect(try await echo(rpc, over: transport) == rpc)
        await transport.close()
        await host.tearDown()
    }

    @Test func limitsHandshakesPerAddressAndInTotal() {
        let limits = RemoteMacHandshakeLimits()
        let peers = (1...5).map { NWEndpoint.Host("192.168.1.\($0)") }
        #expect(limits.allow(peers[0], during: []))
        #expect(limits.allow(peers[0], during: [peers[0]]))
        #expect(!limits.allow(peers[0], during: [peers[0], peers[1], peers[0]]))
        let seven = [peers[0], peers[0], peers[1], peers[1], peers[2], peers[2], peers[3]]
        #expect(limits.allow(peers[4], during: seven))
        #expect(!limits.allow(peers[4], during: seven + [peers[3]]))
    }

    @Test func damagedPairingsAnswerUnavailable() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let damaged = Data("{ not pairings".utf8)
        try damaged.write(to: host.fileURL)
        let code = await host.offers.start()

        await #expect(throws: RemoteMacConnectionError.unavailable) {
            try await connect(dialer(laptop).transport(to: host.paired(at: port)))
        }
        await #expect(throws: RemoteMacConnectionError.unavailable) {
            try await pair(laptop, at: host.address(at: port), code: code)
        }
        await #expect(throws: RemoteMacConnectionError.unavailable) {
            try await unpair(laptop, from: host.paired(at: port))
        }
        #expect(try Data(contentsOf: host.fileURL) == damaged)
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    @Test func newerVersionIsRefused() async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let raw = try await rawConnection(laptop, to: port)
        let coder = RemoteMacFrameCoder()
        try await raw.send(try coder.frame(RemoteMacHello(version: 2, purpose: .connect)))
        #expect(try await everything(from: raw) == coder.frame(RemoteMacAnswer.unsupportedVersion(1)))
        #expect(await host.served().isEmpty)
        await host.tearDown()

        let newer = try await AnsweringHost { _, _ in .unsupportedVersion(2) }
        await #expect(throws: RemoteMacConnectionError.unsupportedVersion) {
            try await connect(dialer(laptop).transport(to: newer.paired))
        }
        newer.stop()
    }

    @Test(arguments: [
        Data([0, 0, 0x10, 0x01]),
        Data([0, 0, 0, 2]) + Data("[]".utf8),
        Data("GET / HTTP/1.1\r\n\r\n".utf8)
    ])
    func anythingElseIsClosedWithoutAnAnswer(bytes: Data) async throws {
        let host = AdmissionHost()
        let port = try await host.start()
        try await host.admit(laptop)
        let raw = try await rawConnection(laptop, to: port)
        try await raw.send(bytes)
        #expect(try await everything(from: raw).isEmpty)
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    @Test func policyStopsBothSides() async throws {
        let policy = Switch()
        let host = AdmissionHost(isAllowed: { policy.ask() })
        let port = try await host.start()
        try await host.admit(laptop)
        let resolver = FakeResolver([.ipv4(.loopback)])
        let banned = RemoteMacDialer(
            identity: laptop, rules: RemoteMacAddressRules(allowsLoopback: true), resolver: resolver,
            isAllowed: { false }
        )
        await #expect(throws: RemoteMacConnectionError.blockedByPolicy) {
            try await connect(banned.transport(to: host.paired(at: port)))
        }
        await #expect(throws: RemoteMacConnectionError.blockedByPolicy) {
            try await banned.pair(at: host.address(at: port), code: PairingCode(), name: "Air")
        }
        await #expect(throws: RemoteMacConnectionError.blockedByPolicy) {
            try await banned.unpair(from: host.paired(at: port))
        }
        #expect(await resolver.names.isEmpty)

        policy.turnOff()
        try await expectClosedWithoutAByte(LoopbackConnection(to: port, using: .tcp))
        try await expectClosedDuringTLS(laptop, at: port)
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    /// The host asks four times: when a connection arrives, when it has read the message, before the
    /// answer, and after the answer. A ban at any of them keeps the laptop out.
    /// ``policyStopsBothSides()`` covers the first.
    @Test(arguments: 1...4)
    func aBanDuringTheHandshakeKeepsThePairedLaptopOut(yeses: Int) async throws {
        let policy = Switch(onFor: yeses)
        let host = AdmissionHost(isAllowed: { policy.ask() })
        let port = try await host.start()
        try await host.admit(laptop)
        let transport = dialer(laptop).transport(to: host.paired(at: port))
        switch yeses {
        case 1, 2:
            await #expect(throws: RemoteMacConnectionError.unreachable) { try await connect(transport) }
        case 3:
            // The answer was on its way already, and then the host closed the connection.
            try await connect(transport)
            #expect(try await Deadline().run { try await transport.receive() } == nil)
        default:
            try await connect(transport)
            #expect(try await echo(rpc, over: transport) == rpc)
        }
        await transport.close()
        #expect(await host.served() == (yeses == 4 ? [laptop.id] : []))
        await host.tearDown()
    }

    /// A ban silences the host, whatever it was about to say.
    @Test(arguments: [
        RemoteMacHello(purpose: .connect),
        RemoteMacHello(purpose: .pair(proof: Data(repeating: 0, count: 32), name: "Air")),
        RemoteMacHello(purpose: .unpair),
        RemoteMacHello(version: 2, purpose: .connect)
    ])
    func aBanDuringTheHandshakeLeavesNoAnswer(hello: RemoteMacHello) async throws {
        // One question comes with the connection. A readable message leads to one more before the answer's.
        for yeses in 1...(hello.version == 1 ? 2 : 1) {
            let policy = Switch(onFor: yeses)
            let host = AdmissionHost(isAllowed: { policy.ask() })
            let raw = try await rawConnection(laptop, to: try await host.start())
            try await raw.send(try RemoteMacFrameCoder().frame(hello))
            #expect(try await everything(from: raw).isEmpty)
            await host.tearDown()
        }
    }

    /// The laptop's ban can also come while it dials. It then sends no message.
    @Test func aBanWhileDialingSendsNothing() async throws {
        let host = try await AnsweringHost { _, _ in .accepted }
        // Asked before the lookup, before the address, and before the message.
        for yeses in 0...3 {
            let policy = Switch(onFor: yeses)
            let transport = dialer(laptop, isAllowed: { policy.ask() }).transport(to: host.paired)
            if yeses < 3 {
                await #expect(throws: RemoteMacConnectionError.blockedByPolicy) { try await connect(transport) }
            } else {
                try await connect(transport)
            }
        }
        host.stop()
        #expect(await host.purposes.reduce(into: []) { $0.append($1) } == [.connect])
    }

    @Test func unlistedAddressIsClosedBeforeTLS() async throws {
        let host = AdmissionHost(allowsLoopback: false)
        let port = try await host.start()
        try await host.admit(laptop)
        // The clock stands still, so the limit on handshakes can't be what closes it.
        try await expectClosedWithoutAByte(LoopbackConnection(to: port, using: .tcp))
        try await expectClosedDuringTLS(laptop, at: port)
        #expect(await host.served().isEmpty)
        await host.tearDown()
    }

    /// The addresses are made up, and the connections are real.
    @Test(arguments: [
        Ends(peer: "192.168.1.2", local: "192.168.1.1", areAccepted: true),
        Ends(peer: "192.168.1.2", local: "100.64.0.1", areAccepted: true),
        // The same two the other way around.
        Ends(peer: "100.64.0.1", local: "192.168.1.2", areAccepted: false),
        Ends(peer: "192.168.1.2", local: "203.0.113.1", areAccepted: false),
        Ends(peer: "203.0.113.1", local: "192.168.1.1", areAccepted: false),
        Ends(peer: "192.168.1.2", local: nil, areAccepted: false)
    ])
    func bothEndsNeedAnAllowedAddress(ends: Ends) async throws {
        let host = AdmissionHost(allowsLoopback: false, endpoints: { _ in
            (.hostPort(host: ends.peer, port: 1), ends.local.map { .hostPort(host: $0, port: 1) })
        })
        let port = try await host.start()
        try await host.admit(laptop)
        if ends.areAccepted {
            let transport = dialer(laptop).transport(to: host.paired(at: port))
            try await connect(transport)
            // The host records the laptop only after its answer is on the way. An echo comes after that.
            #expect(try await echo(rpc, over: transport) == rpc)
            await transport.close()
        } else {
            try await expectClosedWithoutAByte(LoopbackConnection(to: port, using: .tcp))
        }
        #expect(await host.served() == (ends.areAccepted ? [laptop.id] : []))
        await host.tearDown()
    }

    struct Ends: Sendable {
        let peer: NWEndpoint.Host
        let local: NWEndpoint.Host?
        let areAccepted: Bool
    }

    /// The ports tell the two ends apart, because both addresses are 127.0.0.1.
    @Test func endpointsAreThePeerAndThisMac() async throws {
        let listener = try await LoopbackListener(using: .tcp)
        let client = LoopbackConnection(to: listener.port, using: .tcp)
        defer { client.close() }
        try await client.waitUntilReady()
        let accepted = try await FirstValue(stream: listener.connections).next()
        let ends = RemoteMacListener.endpoints(accepted)
        #expect(ends.peer == client.connection.currentPath?.localEndpoint)
        #expect(ends.local == .hostPort(host: .ipv4(.loopback), port: listener.port))
        accepted.cancel()
        listener.stop()
    }

    @Test func eightSilentPeersAreTheMost() async throws {
        // Each connection seems to come from an address of its own.
        let host = AdmissionHost(allowsLoopback: false, endpoints: { connection in
            guard case let .hostPort(_, port) = connection.endpoint else { return (connection.endpoint, nil) }
            let peer = NWEndpoint.Host("10.0.\(port.rawValue >> 8).\(port.rawValue & 0xFF)")
            return (.hostPort(host: peer, port: port), .hostPort(host: "10.0.0.1", port: 1))
        })
        let port = try await host.start()
        let silent = (0..<8).map { _ in LoopbackConnection(to: port, using: .tcp) }
        try await waitForSleepers(8, on: host.clock)
        try await expectClosedWithoutAByte(LoopbackConnection(to: port, using: .tcp))
        #expect(host.clock.sleeperCount == 8)

        host.clock.advance(by: .seconds(5))
        for connection in silent { try await expectClosedWithoutAByte(connection) }
        let next = try await rawConnection(laptop, to: port)
        next.close()
        await host.tearDown()
    }

    // MARK: Helpers

    /// A dialer whose own limits never pass, so a test can't mistake one for a refusal.
    private func dialer(
        _ identity: RemoteMacIdentity,
        isAllowed: @escaping @Sendable () -> Bool = { true }
    ) -> RemoteMacDialer {
        RemoteMacDialer(
            identity: identity, rules: RemoteMacAddressRules(allowsLoopback: true), resolver: SystemResolver(),
            clock: ManualClock(), isAllowed: isAllowed
        )
    }

    @discardableResult
    private func pair(
        _ identity: RemoteMacIdentity, at address: RemoteMacAddress, code: PairingCode, name: String = "Air"
    ) async throws -> PairedHost {
        try await Deadline().run { try await dialer(identity).pair(at: address, code: code, name: name) }
    }

    private func unpair(_ identity: RemoteMacIdentity, from host: PairedHost) async throws {
        try await Deadline().run { try await dialer(identity).unpair(from: host) }
    }

    private func connect(_ transport: any CmxByteTransport) async throws {
        try await Deadline().run { try await transport.connect() }
    }

    private func echo(_ bytes: Data, over transport: any CmxByteTransport) async throws -> Data? {
        try await Deadline().run {
            try await transport.send(bytes)
            return try await transport.receive()
        }
    }

    /// A connection that finished TLS and can send anything.
    private func rawConnection(
        _ identity: RemoteMacIdentity, to port: NWEndpoint.Port
    ) async throws -> LoopbackConnection {
        let raw = LoopbackConnection(to: port, using: try RemoteMacTLS(identity: identity).parameters { _ in true })
        try await raw.waitUntilReady()
        return raw
    }

    /// Everything the host sends until it closes the connection.
    private func everything(from raw: LoopbackConnection) async throws -> Data {
        var received = Data()
        while true {
            do { received += try await raw.receive() } catch is LoopbackConnection.Ended { return received }
        }
    }

    private func expectClosedWithoutAByte(_ connection: LoopbackConnection) async throws {
        await #expect(throws: LoopbackConnection.Ended.self) { try await connection.receive() }
    }

    private func expectClosedDuringTLS(_ identity: RemoteMacIdentity, at port: NWEndpoint.Port) async throws {
        await #expect(throws: LoopbackConnection.Ended.self) { try await rawConnection(identity, to: port) }
    }

    private func waitForSleepers(_ count: Int, on clock: ManualClock) async throws {
        try await Deadline().run { try await clock.waitForSleepers(count) }
    }
}
