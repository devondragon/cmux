import CMUXMobileCore
@testable import CmuxRemoteMac
import CryptoKit
import Foundation
import Network

/// A whole host on 127.0.0.1: a pairings file in its own folder, a code, and a listener that echoes.
struct AdmissionHost: Sendable {
    static let profile = RemoteMacProfile(name: "Studio", deviceID: "device-1", instanceTag: "tag-1")

    let identity: RemoteMacIdentity
    /// Stands still, so nothing times out unless a test moves it.
    let clock = ManualClock()
    let fileURL: URL
    let store: PairedMacStore
    let offers: PairingOffers
    let listener: RemoteMacListener
    /// Runs after a code was used up and before the pairing is saved.
    let afterRedeem = Hook()
    private let laptops: AsyncStream<PairedLaptop>
    private let serving: AsyncStream<PairedLaptop>.Continuation

    /// - Parameters:
    ///   - greeting: What the host sends as soon as it serves a connection.
    ///   - endpoints: The addresses that the listener sees for a connection. The real ones by default.
    init(
        identity: RemoteMacIdentity = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey()),
        allowsLoopback: Bool = true,
        address: NWEndpoint.Host = .ipv4(.loopback),
        greeting: Data = Data(),
        endpoints: @escaping RemoteMacListener.Endpoints = RemoteMacListener.endpoints,
        isAllowed: @escaping @Sendable () -> Bool = { true }
    ) {
        self.identity = identity
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mac-tests-\(UUID().uuidString)")
            .appendingPathComponent("pairings.json")
        store = PairedMacStore(fileURL: fileURL)
        let offers = PairingOffers(clock: clock)
        self.offers = offers
        let (laptops, serving) = AsyncStream<PairedLaptop>.makeStream()
        self.laptops = laptops
        self.serving = serving
        listener = RemoteMacListener(
            identity: identity,
            profile: Self.profile,
            store: store,
            rules: RemoteMacAddressRules(allowsLoopback: allowsLoopback),
            clock: clock,
            isAllowed: isAllowed,
            redeem: { [afterRedeem] proof, host, laptop in
                let reply = await offers.redeem(proof, host: host, laptop: laptop)
                await afterRedeem.run()
                return reply
            },
            address: address,
            endpoints: endpoints,
            serve: { transport, laptop in
                serving.yield(laptop)
                try? await transport.send(greeting)
                while let bytes = try? await transport.receive() { try? await transport.send(bytes) }
                await transport.close()
            }
        )
    }

    /// Listens on a free port.
    func start() async throws -> NWEndpoint.Port {
        let states = await listener.states()
        while true {
            let port = NWEndpoint.Port.forListener()
            await listener.start(port: port.rawValue)
            let outcome = try await FirstValue(stream: states).next {
                $0 == .listening(port: port.rawValue) || $0 == .portInUse(port.rawValue)
            }
            if case .listening = outcome { return port }
        }
    }

    /// Stops listening and deletes the pairings.
    func tearDown() async {
        await listener.stop()
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// Saves a pairing without a code.
    func admit(_ laptop: RemoteMacIdentity) async throws {
        try await store.add(PairedLaptop(id: laptop.id, name: "Air", pairedAt: .now))
    }

    func paired(at port: NWEndpoint.Port) -> PairedHost {
        PairedHost(id: identity.id, profile: Self.profile, address: address(at: port), pairedAt: .now)
    }

    func address(at port: NWEndpoint.Port) -> RemoteMacAddress {
        RemoteMacAddress(host: "127.0.0.1", port: port.rawValue)
    }

    /// Every laptop that was served so far. Call it once, after the last connection.
    func served() async -> [RemoteMacID] {
        serving.finish()
        return await laptops.reduce(into: []) { $0.append($1.id) }
    }
}
