import CMUXMobileCore
import CmuxMobileTransport
import Foundation
import Network
import OSLog

/// The host's side: lets paired Macs in and refuses everyone else.
///
/// A connection passes these checks in order: the addresses of both ends, the limits
/// on unfinished handshakes, policy, TLS, and the first message. TLS proves which key
/// the other Mac has and accepts any. Whether that key may do anything is decided
/// afterwards from the pairings file, for that one connection.
///
/// Until a connection is handed to `serve`, the listener owns it and closes it after
/// five seconds at most. ``stop()`` closes the listener and every connection that is
/// still in its handshake. A connection that was handed to `serve` belongs to the app,
/// which has to close it, also after ``stop()`` and after a removal.
public actor RemoteMacListener {
    /// Finds the two ends of a connection that has not started. The local one can be missing.
    typealias Endpoints = @Sendable (NWConnection) -> (peer: NWEndpoint, local: NWEndpoint?)

    /// What Network.framework says about a connection.
    static let endpoints: Endpoints = { ($0.endpoint, $0.currentPath?.localEndpoint) }

    /// A connection that nobody has been let in on yet.
    private struct Handshake {
        let peer: NWEndpoint.Host
        let connection: CmxNetworkByteTransport
        let limit: Task<Void, Never>
    }

    private enum Event {
        case state(NWListener.State)
        case connection(NWConnection)
    }

    private static let handshakeLimit: Duration = .seconds(5)
    private static let retryDelay: Duration = .seconds(5)

    private let logger = Logger(subsystem: "com.devondragon.dmux", category: "remote-mac")
    private let id: RemoteMacID
    private let tls: RemoteMacTLS
    private let profile: RemoteMacProfile
    private let store: PairedMacStore
    private let rules: RemoteMacAddressRules
    private let limits = RemoteMacHandshakeLimits()
    private let clock: any Clock<Duration>
    private let isAllowed: @Sendable () -> Bool
    private let redeem: @Sendable (Data, RemoteMacID, RemoteMacID) async -> Data?
    private let address: NWEndpoint.Host?
    private let endpoints: Endpoints
    private let serve: @Sendable (any CmxByteTransport, PairedLaptop) async -> Void
    // Network.framework requires a callback queue. The callbacks only fill a stream.
    private let queue = DispatchQueue(label: "com.devondragon.dmux.remote-mac.listener")

    /// The port to listen on, or nil while stopped.
    private var port: UInt16?
    /// Set until macOS has freed the port, so there is never more than one.
    private var listener: NWListener?
    private var isClosing = false
    private var opensWhenClosed = false
    private var retry: Task<Void, Never>?
    private var handshakes: [UUID: Handshake] = [:]

    private var state = RemoteMacListenerState.stopped
    private var stateSubscribers = RemoteMacSubscribers<RemoteMacListenerState>()
    private var pairedSubscribers = RemoteMacSubscribers<PairedLaptop>()
    private var removedSubscribers = RemoteMacSubscribers<RemoteMacID>()

    /// Makes a listener that is stopped.
    ///
    /// - Parameters:
    ///   - identity: This Mac's key.
    ///   - profile: What to tell a laptop that pairs.
    ///   - store: The pairings, which decide who gets in.
    ///   - offers: The code that a laptop has to know to pair.
    ///   - rules: Which addresses may connect.
    ///   - clock: Measures the time limits. The default keeps counting while the Mac sleeps.
    ///   - isAllowed: Whether settings and policy allow connections. It is asked again at every
    ///     step of a handshake and must not block.
    ///   - serve: Takes over a connection from a paired laptop, which already has its answer.
    ///     The laptop may be removed or access may end at this moment, so register the
    ///     connection and then check both again. Close the connection when it is done.
    public init(
        identity: RemoteMacIdentity,
        profile: RemoteMacProfile,
        store: PairedMacStore,
        offers: PairingOffers,
        rules: RemoteMacAddressRules,
        clock: any Clock<Duration> = ContinuousClock(),
        isAllowed: @escaping @Sendable () -> Bool,
        serve: @escaping @Sendable (any CmxByteTransport, PairedLaptop) async -> Void
    ) {
        self.init(
            identity: identity, profile: profile, store: store, rules: rules, clock: clock, isAllowed: isAllowed,
            redeem: { await offers.redeem($0, host: $1, laptop: $2) },
            address: nil, endpoints: Self.endpoints, serve: serve
        )
    }

    /// Makes a listener for a test.
    ///
    /// - Parameters:
    ///   - redeem: Uses up the code for a proof, the host's ID and the laptop's ID.
    ///   - address: The only address to listen on, or nil for all of them.
    ///   - endpoints: Where a connection comes from and arrives. Everything but a test passes
    ///     ``endpoints``.
    init(
        identity: RemoteMacIdentity,
        profile: RemoteMacProfile,
        store: PairedMacStore,
        rules: RemoteMacAddressRules,
        clock: any Clock<Duration>,
        isAllowed: @escaping @Sendable () -> Bool,
        redeem: @escaping @Sendable (Data, RemoteMacID, RemoteMacID) async -> Data?,
        address: NWEndpoint.Host?,
        endpoints: @escaping Endpoints,
        serve: @escaping @Sendable (any CmxByteTransport, PairedLaptop) async -> Void
    ) {
        id = identity.id
        tls = RemoteMacTLS(identity: identity)
        self.profile = profile
        self.store = store
        self.rules = rules
        self.clock = clock
        self.isAllowed = isAllowed
        self.redeem = redeem
        self.address = address
        self.endpoints = endpoints
        self.serve = serve
    }

    deinit {
        // A handshake keeps the listener alive only once `admit` runs, so one may still be waiting.
        for handshake in handshakes.values {
            handshake.limit.cancel()
            Task { await handshake.connection.close() }
        }
        listener?.cancel()
        retry?.cancel()
        stateSubscribers.finish()
        pairedSubscribers.finish()
        removedSubscribers.finish()
    }

    // MARK: Listening

    /// Starts to listen on all of this Mac's addresses, and keeps trying if that fails.
    ///
    /// ``states()`` tells how it went. Another port replaces the current one, and ends the
    /// handshakes that are open. The same port again changes nothing while it is in use here.
    ///
    /// - Parameter port: The TCP port. With 0 macOS picks one.
    public func start(port: UInt16) {
        if port == self.port, listener != nil, !isClosing { return }
        closeEverything()
        self.port = port
        open()
    }

    /// Stops listening and closes every connection that is still in its handshake.
    ///
    /// Connections that were handed to `serve` stay open. Close them in the app.
    public func stop() {
        closeEverything()
        port = nil
        report(.stopped)
    }

    /// Watches what the listener is doing.
    ///
    /// - Returns: The current state and then every new one. It ends when the listener goes away.
    public func states() -> AsyncStream<RemoteMacListenerState> {
        stateSubscribers.subscribe(startingWith: state)
    }

    /// Laptops as they pair, for the Pair sheet.
    ///
    /// - Returns: Each laptop once its pairing is saved. It ends when the listener goes away.
    public func paired() -> AsyncStream<PairedLaptop> {
        pairedSubscribers.subscribe()
    }

    /// Laptops that asked to be removed, after their pairing is gone.
    ///
    /// Close their connections. A removal that couldn't be saved is reported too, because it
    /// holds until the app quits.
    ///
    /// - Returns: The ID of each laptop. It ends when the listener goes away.
    public func removed() -> AsyncStream<RemoteMacID> {
        removedSubscribers.subscribe()
    }

    private func report(_ state: RemoteMacListenerState) {
        guard state != self.state else { return }
        self.state = state
        stateSubscribers.send(state)
    }

    /// Opens the port once the last listener has let go of it.
    private func open() {
        guard listener == nil else {
            opensWhenClosed = true
            return
        }
        guard let port else { return }
        do {
            let listener = try makeListener(port: port)
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            tryLater(because: error)
        }
    }

    private func makeListener(port: UInt16) throws -> NWListener {
        let parameters = try tls.parameters { _ in true }
        let port = NWEndpoint.Port(rawValue: port) ?? .any
        let listener: NWListener
        if let address {
            parameters.requiredLocalEndpoint = .hostPort(host: address, port: port)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: port)
        }

        // One stream keeps the events in order and gives each connection an owner at all times.
        let (events, continuation) = AsyncStream<Event>.makeStream()
        listener.stateUpdateHandler = { state in
            continuation.yield(.state(state))
            if case .cancelled = state { continuation.finish() }
        }
        listener.newConnectionHandler = { connection in
            if case .terminated = continuation.yield(.connection(connection)) { connection.cancel() }
        }
        Task { [weak self] in
            for await event in events {
                if let self {
                    await self.handle(event)
                } else if case let .connection(connection) = event {
                    connection.cancel()
                }
            }
        }
        return listener
    }

    private func handle(_ event: Event) {
        switch event {
        case let .connection(connection):
            accept(connection)
        case .state(.cancelled):
            listener = nil
            isClosing = false
            if opensWhenClosed {
                opensWhenClosed = false
                open()
            }
        case .state(.ready) where !isClosing:
            guard let port = listener?.port?.rawValue else { return }
            logger.info("Listening for paired Macs on port \(port)")
            report(.listening(port: port))
        case let .state(.failed(error)) where !isClosing, let .state(.waiting(error)) where !isClosing:
            closeListener()
            if error == .posix(.EADDRINUSE), let port {
                logger.error("Port \(port) is in use")
                report(.portInUse(port))
            } else {
                tryLater(because: error)
            }
        case .state:
            break
        }
    }

    private func tryLater(because error: any Error) {
        logger.error("Listening for paired Macs failed: \(String(describing: error), privacy: .public)")
        report(.failed(String(describing: error)))
        retry = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.retryDelay)) != nil else { return }
            await self?.openAgain()
        }
    }

    /// Runs in the retry task. A stop or a new start can cancel that task just after its wait ended.
    private func openAgain() {
        guard !Task.isCancelled else { return }
        open()
    }

    private func closeEverything() {
        retry?.cancel()
        retry = nil
        opensWhenClosed = false
        closeListener()
        for id in handshakes.keys { endHandshake(id) }
    }

    private func closeListener() {
        guard let listener, !isClosing else { return }
        isClosing = true
        listener.cancel()
    }

    // MARK: Admission

    /// Starts a handshake, or closes the connection before TLS sends a byte.
    private func accept(_ connection: NWConnection) {
        let ends = endpoints(connection)
        guard !isClosing,
              case let .hostPort(peer, _) = ends.peer,
              case let .hostPort(local, _)? = ends.local,
              rules.accepts(peer: peer, local: local),
              limits.allow(peer, during: handshakes.values.map(\.peer)),
              isAllowed() else {
            logger.info("Refused a connection from \(String(describing: connection.endpoint), privacy: .private)")
            connection.cancel()
            return
        }
        let handshake = UUID()
        let transport = CmxNetworkByteTransport(acceptedConnection: connection)
        // Covers TLS and the first message together. Closing ends whatever waits for the peer.
        let limit = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.handshakeLimit)) != nil else { return }
            await self?.endHandshake(handshake)
        }
        handshakes[handshake] = Handshake(peer: peer, connection: transport, limit: limit)
        Task { [weak self, serve] in
            guard let (transport, laptop) = await self?.admit(connection, transport, handshake) else { return }
            await serve(transport, laptop)
        }
    }

    /// Finishes a handshake.
    ///
    /// - Returns: The connection and its laptop when it was let in. In every other case the
    ///   connection is closed.
    private func admit(
        _ connection: NWConnection, _ transport: CmxNetworkByteTransport, _ handshake: UUID
    ) async -> (RemoteMacTransport, PairedLaptop)? {
        var link = RemoteMacLink(transport)
        var admitted: PairedLaptop?
        do {
            try await transport.connect()
            if let peer = tls.peerID(of: connection) {
                var answer: RemoteMacAnswer?
                do {
                    let purpose = try await link.read(RemoteMacHello.self).purpose
                    if isOpen(handshake) { (answer, admitted) = await decide(purpose, from: peer, handshake) }
                } catch is RemoteMacHello.UnsupportedVersion {
                    answer = .unsupportedVersion(RemoteMacHello.currentVersion)
                }
                // The only place that answers. A host that may not accept anyone says nothing.
                if let answer, isOpen(handshake) { try await link.send(answer) } else { admitted = nil }
            }
        } catch {
            // Not a dmux laptop, or it left. It gets no answer.
            admitted = nil
        }
        guard let admitted, isOpen(handshake) else {
            endHandshake(handshake)
            return nil
        }
        // Nothing may suspend between the check and this, or a stop could miss the connection.
        handshakes.removeValue(forKey: handshake)?.limit.cancel()
        return (RemoteMacTransport(link), admitted)
    }

    /// Chooses the answer for a key that TLS proved.
    ///
    /// - Returns: The answer, or nil when the handshake ended meanwhile. The laptop comes with
    ///   it only when it may connect.
    private func decide(
        _ purpose: RemoteMacHello.Purpose, from peer: RemoteMacID, _ handshake: UUID
    ) async -> (RemoteMacAnswer?, PairedLaptop?) {
        do {
            switch purpose {
            case .connect:
                guard let laptop = try await store.laptop(peer) else { return (.notPaired, nil) }
                return (.accepted, laptop)
            case let .pair(proof, name):
                guard let reply = await redeem(proof, id, peer) else { return (.codeNotAccepted, nil) }
                // The code is used up, so canceling it can't stop this pairing any more.
                guard isOpen(handshake) else { return (nil, nil) }
                let laptop = PairedLaptop(id: peer, name: name, pairedAt: Date())
                try await store.add(laptop)
                pairedSubscribers.send(laptop)
                return (.paired(proof: reply, profile: profile), nil)
            case .unpair:
                guard try await store.laptop(peer) != nil else { return (.notPaired, nil) }
                // Sent even when saving fails, because the store refuses the laptop from now on.
                defer { removedSubscribers.send(peer) }
                try await store.removeLaptop(peer)
                return (.unpaired, nil)
            }
        } catch {
            logger.error("The pairings can't be used: \(String(describing: error), privacy: .public)")
            return (.unavailable, nil)
        }
    }

    /// Whether a handshake may go on. A stop, the time limit and policy all end it.
    private func isOpen(_ handshake: UUID) -> Bool {
        handshakes[handshake] != nil && isAllowed()
    }

    /// Closes a connection that wasn't let in. An answer that was sent still arrives.
    private func endHandshake(_ handshake: UUID) {
        guard let ended = handshakes.removeValue(forKey: handshake) else { return }
        ended.limit.cancel()
        Task { await ended.connection.close() }
    }
}
