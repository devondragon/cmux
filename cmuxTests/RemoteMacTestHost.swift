import CMUXMobileCore
@testable import CmuxRemoteMac
import CryptoKit
import Foundation
import Network
import Observation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A host with its own file, settings, keychain and connections. It listens on 127.0.0.1 only,
/// unless a test gives it another address.
@MainActor
@Observable
final class RemoteMacTestHost {
    nonisolated static let profile = RemoteMacProfile(name: "Studio", instanceTag: "tag-1")

    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("remote-mac-host-\(UUID().uuidString)", isDirectory: true)
    let identity: RemoteMacIdentity
    let keychain: RemoteMacTestKeychain
    let preferences: RemoteMacPreferences
    let store: PairedMacStore
    let registry: MobileHostConnectionRegistry
    /// Only this host hears about policy changes posted here.
    let center = NotificationCenter()
    /// What this host says about itself.
    let profile: RemoteMacProfile
    /// Between using up a code and saving the pairing.
    let pairingGate = RemoteMacTestGate()
    /// Every request that arrived, with its answer.
    let requests = RemoteMacTestRequests()
    private(set) var host: RemoteMacHost!
    /// How many App Nap exceptions the host holds.
    private(set) var activities = 0
    /// How many times the host keeps this Mac from sleeping at the moment.
    private(set) var sleepActivities = 0
    /// Says whether this Mac is on power. Until a test does, the host doesn't know.
    let power: AsyncStream<Bool>.Continuation
    /// The ports that are announced on the local network now.
    private(set) var announcedPorts: [UInt16] = []
    /// What the host calls itself there.
    private(set) var announcedName: String?
    private let suiteName = "remote-mac-host-\(UUID().uuidString)"

    var pairingsFile: URL { folder.appendingPathComponent("pairings.json") }

    init(
        registry: MobileHostConnectionRegistry = MobileHostConnectionRegistry(),
        profile: RemoteMacProfile = RemoteMacTestHost.profile,
        showsKeychainPrompt: Bool = false,
        address: NWEndpoint.Host = .ipv4(.loopback),
        handleLayout: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult? = { _ in nil }
    ) {
        let key = P256.Signing.PrivateKey()
        identity = RemoteMacIdentity(privateKey: key)
        keychain = RemoteMacTestKeychain(key: key.rawRepresentation, showsPrompt: showsKeychainPrompt)
        preferences = RemoteMacPreferences(defaults: UserDefaults(suiteName: suiteName)!)
        store = PairedMacStore(fileURL: folder.appendingPathComponent("pairings.json"))
        self.registry = registry
        self.profile = profile
        let requests = requests
        let store = store
        let offers = PairingOffers()
        let pairingGate = pairingGate
        let (powerChanges, power) = AsyncStream<Bool>.makeStream()
        self.power = power
        host = RemoteMacHost(
            preferences: preferences,
            store: store,
            keys: RemoteMacKeyStore(keychain: keychain),
            offers: offers,
            registry: registry,
            notificationCenter: center,
            isBanned: { MobileRemoteControlPolicy.isDisabled },
            profile: { profile },
            handleLayout: handleLayout,
            avoidAppNap: { [weak self] in
                self?.activities += 1
                return { self?.activities -= 1 }
            },
            preventSleep: { [weak self] in
                self?.sleepActivities += 1
                return { self?.sleepActivities -= 1 }
            },
            power: { powerChanges },
            announce: { [weak self] name, port in
                self?.announcedName = name
                self?.announcedPorts.append(port)
                return { self?.announcedPorts.removeAll { $0 == port } }
            },
            makeListener: { identity, profile, isAllowed, serve in
                RemoteMacListener(
                    identity: identity, profile: profile, store: store,
                    rules: RemoteMacAddressRules(allowsLoopback: true), clock: ContinuousClock(),
                    isAllowed: isAllowed,
                    redeem: {
                        let reply = await offers.redeem($0, host: $1, laptop: $2)
                        await pairingGate.pass()
                        return reply
                    },
                    address: address, endpoints: RemoteMacListener.endpoints,
                    serve: { await serve(RemoteMacRecordingTransport($0, requests: requests), $1) }
                )
            }
        )
    }

    /// Starts the host, turns the setting on and waits until it listens on a free port.
    func listen() async {
        await host.start()
        await listenOnAFreePort()
    }

    func listenOnAFreePort() async {
        while true {
            // Below the range that macOS hands to clients, so a client never takes it.
            let port = UInt16.random(in: 30_000..<47_000)
            // The port first, so a test never uses the one that the user's dmux listens on.
            await host.setPort(port)
            await host.setAllowsConnections(true)
            await wait { host.state == .listening(port: port) || host.state == .portInUse(port) }
            guard case .portInUse = host.state else { return }
        }
    }

    func tearDown() async {
        await host.stop()
        // A test can take away the right to change the folder.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    /// Waits for something that the host publishes, for 10 seconds at most.
    func wait(until condition: () -> Bool) async {
        let (changes, change) = AsyncStream<Bool>.makeStream()
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            change.yield(false)
        }
        defer { deadline.cancel() }
        while !condition() {
            withObservationTracking { _ = condition() } onChange: { change.yield(true) }
            for await isInTime in changes {
                guard isInTime else {
                    Issue.record("The host didn't get there: \(host.state), connected \(host.connected.count), laptops \(host.laptops.count)")
                    return
                }
                break
            }
        }
    }

    /// Waits until the host keeps this Mac awake that many times.
    func waitForSleepActivities(_ count: Int) async {
        await wait { sleepActivities == count }
        #expect(sleepActivities == count)
    }

    /// Waits until exactly these ports are announced on the local network.
    func waitForAnnouncedPorts(_ ports: [UInt16]) async {
        await wait { announcedPorts == ports }
        #expect(announcedPorts == ports)
    }

    // MARK: Laptops

    /// Makes a laptop that is paired already.
    func pairedLaptop() async throws -> RemoteMacIdentity {
        let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
        try await store.add(PairedLaptop(id: laptop.id, name: "Air", pairedAt: Date()))
        return laptop
    }

    /// What a laptop has saved about this host.
    var saved: PairedHost {
        PairedHost(
            id: identity.id, profile: profile,
            address: RemoteMacAddress(host: "127.0.0.1", port: preferences.port), pairedAt: Date()
        )
    }

    func dialer(for laptop: RemoteMacIdentity) -> RemoteMacDialer {
        RemoteMacDialer(identity: laptop, rules: RemoteMacAddressRules(allowsLoopback: true), isAllowed: { true })
    }

    /// Connects over the network, and checks that the host answers.
    func connect(_ laptop: RemoteMacIdentity) async throws -> PairedMacTestClient {
        let transport = dialer(for: laptop).transport(to: saved)
        try await transport.connect()
        let client = PairedMacTestClient(transport)
        guard await client.isAnswered() else { throw PairedMacTestClient.Ended() }
        return client
    }
}
