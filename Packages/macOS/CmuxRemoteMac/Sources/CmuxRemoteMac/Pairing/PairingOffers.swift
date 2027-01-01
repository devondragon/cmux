import Foundation

/// The host's current pairing code, if it is showing one.
///
/// A code works once and for a limited time, and exists only in memory. A wrong proof
/// doesn't end it. Otherwise anyone on the network could block pairing.
///
/// ```swift
/// let offers = PairingOffers()
/// let code = await offers.start()
/// // Show code.display. When a laptop sends its proof:
/// let reply = await offers.redeem(proof, host: hostID, laptop: laptopID)
/// ```
public actor PairingOffers {
    private struct Offer {
        let code: PairingCode
        let hasExpired: @Sendable () -> Bool
        /// Returns once it has expired, or throws when the task is canceled.
        let waitForExpiry: @Sendable () async throws -> Void
    }

    /// How long a code works unless the host is made with another lifetime: 10 minutes.
    public static let defaultLifetime: Duration = .seconds(600)

    private let lifetime: Duration
    private let clock: any Clock<Duration>
    /// Checked when no code is active, so that every refusal does the same work.
    private let decoy: PairingCode
    private var offer: Offer?
    private var isOpen = false
    private var subscribers = RemoteMacSubscribers<Bool>()
    /// Tells the subscribers when the current code expires. Nothing else depends on it.
    private var expiry: Task<Void, Never>?

    /// Makes a host that shows no code yet.
    ///
    /// - Parameter lifetime: How long each code works. The default is ``defaultLifetime``.
    /// - Parameter clock: Measures the lifetime. The default keeps counting while the Mac sleeps.
    public init(lifetime: Duration = PairingOffers.defaultLifetime, clock: any Clock<Duration> = ContinuousClock()) {
        self.init(lifetime: lifetime, clock: clock, decoy: PairingCode())
    }

    /// Lets a test know the decoy, to check that it never works.
    init(lifetime: Duration, clock: any Clock<Duration>, decoy: PairingCode) {
        self.lifetime = lifetime
        self.clock = clock
        self.decoy = decoy
    }

    deinit {
        expiry?.cancel()
        subscribers.finish()
    }

    /// Watches whether there is a code that works.
    ///
    /// - Returns: The current answer and then every change. It ends when this object goes away.
    public func states() -> AsyncStream<Bool> {
        let states = subscribers.subscribe(startingWith: isOpen)
        if let offer { tellWhenItExpires(offer) }
        return states
    }

    /// Makes a new code, which replaces any current one.
    ///
    /// - Returns: The code to show.
    public func start() -> PairingCode {
        let code = PairingCode()
        // Without `self.`, Darwin's `clock()` function also matches and this doesn't compile.
        let offer = offer(code, on: self.clock)
        self.offer = offer
        report()
        tellWhenItExpires(offer)
        return code
    }

    /// Ends the current code, if there is one.
    public func cancel() {
        end()
    }

    /// Uses up the code when a laptop's proof is right.
    ///
    /// The result is nil for a wrong proof and when no code is active. The laptop must
    /// not learn which it was, so both take the same work.
    ///
    /// - Parameter proof: The bytes that the laptop sent.
    /// - Parameter host: This Mac's identity.
    /// - Parameter laptop: The laptop's identity, from its TLS key.
    /// - Returns: The host's proof to send back, or nil.
    public func redeem(_ proof: Data, host: RemoteMacID, laptop: RemoteMacID) -> Data? {
        // Nothing here may suspend. Two right proofs at once must not both find the code.
        let active = offer.flatMap { $0.hasExpired() ? nil : $0 }
        if active == nil { end() }
        // A quicker refusal without a code would tell the network whether pairing is open.
        let isRight = (active?.code ?? decoy).accepts(proof, role: .laptop, host: host, laptop: laptop)
        guard let active, isRight else { return nil }
        end()
        return active.code.proof(.host, host: host, laptop: laptop)
    }

    private func end() {
        offer = nil
        expiry?.cancel()
        expiry = nil
        report()
    }

    private func report() {
        guard isOpen != (offer != nil) else { return }
        isOpen.toggle()
        subscribers.send(isOpen)
    }

    /// Replaces the wait for an earlier code. Without subscribers there is nobody to tell.
    private func tellWhenItExpires(_ offer: Offer) {
        guard !subscribers.isEmpty else { return }
        expiry?.cancel()
        expiry = Task { [weak self] in
            guard (try? await offer.waitForExpiry()) != nil else { return }
            await self?.endIfExpired()
        }
    }

    private func endIfExpired() {
        guard let offer, offer.hasExpired() else { return }
        end()
    }

    /// Reads the clock on every check, so a late timer can't extend a code.
    private func offer(_ code: PairingCode, on clock: some Clock<Duration>) -> Offer {
        let deadline = clock.now.advanced(by: lifetime)
        return Offer(
            code: code, hasExpired: { clock.now >= deadline },
            waitForExpiry: { try await clock.sleep(until: deadline, tolerance: nil) }
        )
    }
}
