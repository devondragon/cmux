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

    /// How long a code works unless the host is made with another lifetime: 10 minutes.
    public static let defaultLifetime: Duration = .seconds(600)

    private let lifetime: Duration
    private let clock: any Clock<Duration>
    /// Checked when no code is active, so that every refusal does the same work.
    private let decoy: PairingCode
    private var offer: Offer?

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
    /// not learn which it was, so both take the same work.
    ///
    /// - Parameter proof: The bytes that the laptop sent.
    /// - Parameter host: This Mac's identity.
    /// - Parameter laptop: The laptop's identity, from its TLS key.
    /// - Returns: The host's proof to send back, or nil.
    public func redeem(_ proof: Data, host: RemoteMacID, laptop: RemoteMacID) -> Data? {
        // Nothing here may suspend. Two right proofs at once must not both find the code.
        let active = offer.flatMap { $0.hasExpired() ? nil : $0 }
        if active == nil { offer = nil }
        // A quicker refusal without a code would tell the network whether pairing is open.
        let isRight = (active?.code ?? decoy).accepts(proof, role: .laptop, host: host, laptop: laptop)
        guard let active, isRight else { return nil }
        offer = nil
        return active.code.proof(.host, host: host, laptop: laptop)
    }

    /// Reads the clock on every check, so a late timer can't extend a code.
    private func expiry(on clock: some Clock<Duration>) -> @Sendable () -> Bool {
        let deadline = clock.now.advanced(by: lifetime)
        return { clock.now >= deadline }
    }
}
