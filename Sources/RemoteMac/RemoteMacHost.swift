import CMUXMobileCore
import CmuxMobileTransport
import CmuxRemoteMac
import CmuxSettings
import Foundation
import Observation
import OSLog
import Security

/// Fork: lets paired Macs use this Mac's workspaces while the setting is on.
///
/// The listener decides who gets in. From then on a connection belongs to this type, which ends
/// it when the pairing is removed, the setting is turned off, a policy forbids it, the pairings
/// can't be read or the app quits.
///
/// Ending access always goes in this order: first the setting, the policy, the pairing or the quit changes,
/// and then the registered connections close. A new connection goes the other way: it is
/// registered first and then checked. So one of the two always sees the other.
@MainActor
@Observable
final class RemoteMacHost {
    /// Why there is no pairing code.
    enum PairingError: Error, Equatable {
        /// The setting is off, a policy forbids connections, or the host is stopped.
        case connectionsNotAllowed
    }

    /// Makes a stopped listener. The closures say whether connections are allowed and take one over.
    typealias MakeListener = @MainActor (
        RemoteMacIdentity,
        RemoteMacProfile,
        _ isAllowed: @escaping @Sendable () -> Bool,
        _ serve: @escaping @Sendable (any CmxByteTransport, PairedLaptop) async -> Void
    ) -> RemoteMacListener

    /// What the listener is doing.
    private(set) var state = RemoteMacListenerState.stopped
    /// Why this Mac's key can't be used. Nothing listens then. Turning the setting off and on tries again.
    private(set) var keyError: RemoteMacKeyError?
    /// The Macs that may connect, as last read.
    private(set) var laptops: [PairedLaptop] = []
    /// Whether the pairings file is there but can't be used. Nobody can connect or pair then.
    private(set) var pairingsAreUnreadable = false
    /// The Macs with an open connection.
    var connected: Set<RemoteMacID> { Set(connectionCounts.keys) }
    /// Whether a policy forbids connections to this Mac, as last announced.
    private(set) var isBannedByPolicy = false
    /// The setting. Unlike ``preferences``, this can be observed.
    var allowsConnections: Bool {
        access(keyPath: \.allowsConnections)
        return preferences.allowsConnections
    }
    /// The port to listen on. Unlike ``preferences``, this can be observed.
    var port: UInt16 {
        access(keyPath: \.port)
        return preferences.port
    }
    /// Whether this Mac should listen and doesn't yet, and nobody knows a reason why it can't.
    ///
    /// This can last as long as a keychain prompt.
    var isStarting: Bool {
        guard allowsConnections, !isBannedByPolicy, keyError == nil, !pairingsAreUnreadable else { return false }
        return switch state {
        case .stopped: true
        // It still has the port from before a change.
        case .listening(let current), .portInUse(let current): current != port
        case .failed: false
        }
    }

    let preferences: RemoteMacPreferences
    /// Whether the app is quitting. Nobody may connect then.
    @ObservationIgnored private(set) var isQuitting = false

    private var connectionCounts: [RemoteMacID: Int] = [:]

    private let store: PairedMacStore
    private let keys: RemoteMacKeyStore
    private let offers: PairingOffers
    private let registry: MobileHostConnectionRegistry
    private let notificationCenter: NotificationCenter
    private let isBanned: @Sendable () -> Bool
    private let profile: @Sendable () async -> RemoteMacProfile
    private let handleLayout: @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult?
    private let keepAwake: @MainActor () -> @MainActor () -> Void
    private let makeListener: MakeListener
    private let logger = Logger(subsystem: "com.devondragon.dmux", category: "remote-mac")

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var watches: [Task<Void, Never>] = []
    /// Made once the key is known, and then kept.
    @ObservationIgnored private var listener: RemoteMacListener?
    /// What a laptop calls this Mac: the ID of the key that it proved.
    @ObservationIgnored private var hostDeviceID: String?
    /// The last change to the listener. The next one waits for it, so they can't overtake each other.
    @ObservationIgnored private var listenerChange: Task<Void, Never>?
    @ObservationIgnored private var endActivity: (@MainActor () -> Void)?
    @ObservationIgnored private var pairedSubscribers: [UUID: AsyncStream<PairedLaptop>.Continuation] = [:]

    /// Makes a host that does nothing until ``start()``.
    ///
    /// - Parameters:
    ///   - notificationCenter: Where changes of managed policy are announced.
    ///   - isBanned: Whether a policy forbids connections to this Mac.
    ///   - profile: What to tell a laptop that pairs. Asked once, before the first time the host listens.
    ///   - handleLayout: Answers the layout requests, and returns nil for every other one.
    ///   - keepAwake: Keeps App Nap away until the closure it returns is called.
    init(
        preferences: RemoteMacPreferences,
        store: PairedMacStore,
        keys: RemoteMacKeyStore,
        offers: PairingOffers,
        registry: MobileHostConnectionRegistry,
        notificationCenter: NotificationCenter,
        isBanned: @escaping @Sendable () -> Bool,
        profile: @escaping @Sendable () async -> RemoteMacProfile,
        handleLayout: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult?,
        keepAwake: @escaping @MainActor () -> @MainActor () -> Void,
        makeListener: @escaping MakeListener
    ) {
        self.preferences = preferences
        self.store = store
        self.keys = keys
        self.offers = offers
        self.registry = registry
        self.notificationCenter = notificationCenter
        self.isBanned = isBanned
        self.profile = profile
        self.handleLayout = handleLayout
        self.keepAwake = keepAwake
        self.makeListener = makeListener
    }

    // MARK: Turning it on and off

    /// Reads the pairings, and listens if the setting is on.
    func start() async {
        guard !isStarted else { return }
        isStarted = true
        // Subscribed before the first look, so no change is missed.
        let policyChanges = ManagedDevicePolicy.changeSignals(notificationCenter: notificationCenter)
        isBannedByPolicy = isBanned()
        watches = [
            Task { [weak self] in
                for await _ in policyChanges { await self?.policyMayHaveChanged() }
            },
            Task { [weak self, store] in
                for await pairings in await store.changes() { await self?.show(pairings) }
            }
        ]
        await readPairings()
        await update()
    }

    /// Stops listening and ends every connection from a paired Mac. The setting stays as it is.
    func stop() async {
        isStarted = false
        for watch in watches { watch.cancel() }
        watches = []
        await update()
    }

    /// Changes the setting. Turning it off ends every connection and the pairing code, and keeps the pairings.
    ///
    /// Turning it on can wait for as long as macOS shows a keychain prompt.
    func setAllowsConnections(_ on: Bool) async {
        withMutation(keyPath: \.allowsConnections) { preferences.allowsConnections = on }
        if on { await readPairings() }
        await update()
    }

    /// Changes the port. Open connections stay.
    func setPort(_ port: UInt16) async {
        withMutation(keyPath: \.port) { preferences.port = port }
        await update()
    }

    /// Ends every connection while the app quits. If the quit is stopped, the host listens again.
    ///
    /// Before the app exits, it ends agents and waits for terminals. Their workspaces close one by
    /// one, and a laptop would take that for workspaces that the user closed.
    func setQuitting(_ quitting: Bool) {
        isQuitting = quitting
        guard isStarted else { return }
        // At once, so nothing that closes from here on reaches a laptop.
        if quitting { disconnect(nil) }
        Task { await update() }
    }

    private var isAllowed: Bool {
        isStarted && !isQuitting && preferences.allowsConnections && !isBanned()
    }

    private func policyMayHaveChanged() async {
        let banned = isBanned()
        // Other policies are announced too, and must not cause another keychain prompt.
        guard banned || isBannedByPolicy else { return }
        isBannedByPolicy = banned
        await update()
    }

    /// Makes the listener, the connections and the code match what is allowed now.
    private func update() async {
        if isAllowed { await prepareListener() }
        guard !isAllowed else { return await changeListener() }
        keyError = nil
        let closing = disconnect(nil)
        await offers.cancel()
        await changeListener()
        await closing.value
    }

    /// Makes the listener once the keychain gives out the key.
    private func prepareListener() async {
        guard listener == nil else { return }
        do {
            let identity = try await keys.identity()
            await addListener(identity: identity, profile: await profile())
        } catch {
            // The setting can be turned off and on during a keychain prompt, and then this runs
            // twice. The other attempt may have worked.
            guard listener == nil, isAllowed else { return }
            logger.error("This Mac's key can't be used: \(String(describing: error), privacy: .public)")
            keyError = error as? RemoteMacKeyError ?? .unavailable(errSecInternalError)
        }
    }

    private func addListener(identity: RemoteMacIdentity, profile: RemoteMacProfile) async {
        let new = makeListener(
            identity,
            profile,
            { [preferences, isBanned] in preferences.allowsConnections && !isBanned() },
            { [weak self] transport, laptop in
                guard let self else { return await transport.close() }
                await serve(transport, for: laptop)
            }
        )
        // Subscribed before it listens, so no removal is missed.
        let states = await new.states()
        let removed = await new.removed()
        let paired = await new.paired()
        guard listener == nil else { return }
        listener = new
        keyError = nil
        hostDeviceID = identity.id.hex
        Task { [weak self] in
            for await state in states { self?.show(state) }
        }
        Task { [weak self] in
            // The pairing is gone, even when that couldn't be saved.
            for await id in removed { self?.disconnect(id) }
        }
        Task { [weak self] in
            for await laptop in paired { self?.announce(laptop) }
        }
    }

    /// Starts, moves or stops the listener, whichever is right once earlier changes are done.
    private func changeListener() async {
        let previous = listenerChange
        let change = Task { [weak self] in
            await previous?.value
            guard let self, let listener else { return }
            if isAllowed {
                await listener.start(port: preferences.port)
            } else {
                await listener.stop()
            }
        }
        listenerChange = change
        await change.value
    }

    private func show(_ new: RemoteMacListenerState) {
        state = new
        if case .listening = new {
            if endActivity == nil { endActivity = keepAwake() }
        } else {
            endActivity?()
            endActivity = nil
        }
    }

    // MARK: Pairings

    /// Makes a pairing code, which replaces the current one.
    ///
    /// - Throws: ``PairingError``, `RemoteMacKeyError` when this Mac's key can't be used, or
    ///   `PairedMacStoreError.unreadable` when a new pairing couldn't be saved.
    func startPairing() async throws -> PairingCode {
        guard isAllowed else { throw PairingError.connectionsNotAllowed }
        if let keyError { throw keyError }
        await readPairings()
        if pairingsAreUnreadable { throw PairedMacStoreError.unreadable }
        let code = await offers.start()
        guard isAllowed else {
            // This may have run after the cancel that came with the change.
            await offers.cancel()
            throw PairingError.connectionsNotAllowed
        }
        return code
    }

    /// Ends the current pairing code.
    func cancelPairing() async {
        await offers.cancel()
    }

    /// Watches for Macs that pair.
    ///
    /// - Returns: Each Mac that pairs from now on. It doesn't end while this host exists.
    func paired() -> AsyncStream<PairedLaptop> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PairedLaptop>.makeStream()
        pairedSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in self?.pairedSubscribers[id] = nil }
        }
        return stream
    }

    private func announce(_ laptop: PairedLaptop) {
        for subscriber in pairedSubscribers.values { subscriber.yield(laptop) }
    }

    /// Ends a Mac's access, and closes its connections.
    ///
    /// - Throws: `PairedMacStoreError` when the removal couldn't be saved. Access has ended anyway,
    ///   but the Mac may be able to connect again after the app restarts.
    func remove(_ id: RemoteMacID) async throws {
        var failure: (any Error)?
        do { try await store.removeLaptop(id) } catch { failure = error }
        let closing = disconnect(id)
        // The store reports no change while it can't read the file.
        laptops.removeAll { $0.id == id }
        if failure as? PairedMacStoreError == .unreadable { refuseEveryone() }
        await closing.value
        if let failure { throw failure }
    }

    /// Reads the pairings file again. ``laptops`` follows when they changed.
    func readPairings() async {
        do {
            _ = try await store.pairings()
            pairingsCanBeRead()
        } catch {
            refuseEveryone()
        }
    }

    private func show(_ pairings: PairedMacs) async {
        laptops = pairings.laptops
        for id in connected where !pairings.laptops.contains(where: { $0.id == id }) {
            // This news can be older than the connection, so the check asks the store, and
            // disconnects the Mac if it is gone.
            _ = await mayConnect(id)
        }
    }

    private func pairingsCanBeRead() {
        // Asked for every request, so it must not announce a change when there is none.
        if pairingsAreUnreadable { pairingsAreUnreadable = false }
    }

    private func refuseEveryone() {
        if !pairingsAreUnreadable { logger.error("The pairings can't be read, so no Mac may connect") }
        pairingsAreUnreadable = true
        disconnect(nil)
    }

    // MARK: Connections

    /// Serves a connection that the listener let in, until either side ends it.
    func serve(_ transport: any CmxByteTransport, for laptop: PairedLaptop) async {
        let id = laptop.id
        connectionCounts[id, default: 0] += 1
        defer {
            let left = connectionCounts[id, default: 1] - 1
            connectionCounts[id] = left > 0 ? left : nil
        }
        _ = await MobileHostService.acceptTransport(
            transport,
            authorization: .pairedMac(id),
            registry: registry,
            hostDeviceID: hostDeviceID,
            remoteControlDisabledByPolicy: isBanned,
            peerRequestHandler: handleLayout,
            isCurrent: { [weak self] in await self?.mayConnect(id) ?? false }
        )
    }

    /// Whether a Mac has access right now. Asked before and after its connection is registered, and
    /// for every request.
    ///
    /// A no also disconnects whoever lost access. Nothing else may have noticed yet, and an idle
    /// Mac would keep getting events.
    ///
    /// The store reads its file each time, which takes about 0.05 ms. Nothing watches the file, so
    /// a change made outside dmux counts from the next time it is read. The setting and the
    /// pairings change only in dmux's own windows, or when a paired Mac removes itself.
    private func mayConnect(_ id: RemoteMacID) async -> Bool {
        guard isAllowed else {
            disconnect(nil)
            return false
        }
        do {
            let laptop = try await store.laptop(id)
            pairingsCanBeRead()
            guard laptop != nil else {
                disconnect(id)
                return false
            }
            // The setting or a policy can change during the read.
            guard isAllowed else {
                disconnect(nil)
                return false
            }
            return true
        } catch {
            refuseEveryone()
            return false
        }
    }

    /// Closes the connections of one Mac, or of all paired Macs. Call it after their access has ended.
    ///
    /// They leave the registry before this returns, so they get no more events.
    ///
    /// - Returns: A task that ends when they are closed.
    @discardableResult
    private func disconnect(_ id: RemoteMacID?) -> Task<Void, Never> {
        let connections = registry.removePairedMacs(id)
        return Task {
            await withTaskGroup(of: Void.self) { group in
                for connection in connections {
                    group.addTask { await connection.close(reason: "paired Mac lost access") }
                }
            }
        }
    }
}
