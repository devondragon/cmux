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
    }

    private let lifetime: Duration
    private let clock: any Clock<Duration>
    private var offer: Offer?

    /// Makes a host that shows no code yet.
    ///
    /// - Parameter lifetime: How long each code works. The default is 10 minutes.
    /// - Parameter clock: Measures the lifetime. The default keeps counting while the Mac sleeps.
    public init(lifetime: Duration = .seconds(600), clock: any Clock<Duration> = ContinuousClock()) {
        self.lifetime = lifetime
        self.clock = clock
    }

    /// Makes a new code, which replaces any current one.
    ///
    /// - Returns: The code to show.
    public func start() -> PairingCode {
        let code = PairingCode()
        // Without `self.`, Darwin's `clock()` function also matches and this doesn't compile.
        offer = Offer(code: code, hasExpired: expiry(on: self.clock))
        return code
    }

    /// Ends the current code, if there is one.
    public func cancel() {
        offer = nil
    }

    /// Uses up the code when a laptop's proof is right.
    ///
    /// The result is nil for a wrong proof and when no code is active. The laptop must
    /// not learn which it was.
    ///
    /// - Parameter proof: The bytes that the laptop sent.
    /// - Parameter host: This Mac's identity.
    /// - Parameter laptop: The laptop's identity, from its TLS key.
    /// - Returns: The host's proof to send back, or nil.
    public func redeem(_ proof: Data, host: RemoteMacID, laptop: RemoteMacID) -> Data? {
        // Nothing here may suspend. Two right proofs at once must not both find the code.
        guard let offer else { return nil }
        guard !offer.hasExpired() else {
            self.offer = nil
            return nil
        }
        guard offer.code.accepts(proof, role: .laptop, host: host, laptop: laptop) else { return nil }
        self.offer = nil
        return offer.code.proof(.host, host: host, laptop: laptop)
    }

    /// Reads the clock on every check, so a late timer can't extend a code.
    private func expiry(on clock: some Clock<Duration>) -> @Sendable () -> Bool {
        let deadline = clock.now.advanced(by: lifetime)
        return { clock.now >= deadline }
    }
}
