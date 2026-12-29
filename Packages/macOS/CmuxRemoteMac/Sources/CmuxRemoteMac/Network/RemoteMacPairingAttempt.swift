/// A host that was asked to pair, and what comes of it.
///
/// The host saves the pairing before it answers. So whoever doesn't want the pairing any more, or
/// doesn't get to know the answer, has to ask the host to forget it with
/// ``RemoteMacDialer/unpair(from:)``.
public struct RemoteMacPairingAttempt: Sendable {
    /// How the attempt ended.
    public enum Answer: Equatable, Sendable {
        /// The host knows the code and has saved this Mac. The value is what to save here.
        case paired(PairedHost)
        /// The host said no, or it couldn't prove that it knows the code. It hasn't saved this Mac.
        case refused(RemoteMacConnectionError)
        /// The connection ended without an answer. The host may have saved this Mac.
        case unknown
    }

    /// The identity of the key that the host proved. Nobody has checked yet that it is the right host.
    public let host: RemoteMacID
    /// Ends within the dialer's time limit, no matter whether the task that started it was canceled.
    public let answer: Task<Answer, Never>

    /// Makes an attempt.
    ///
    /// - Parameters:
    ///   - host: The identity of the key that the host proved.
    ///   - answer: Waits for the outcome.
    public init(host: RemoteMacID, answer: Task<Answer, Never>) {
        self.host = host
        self.answer = answer
    }
}
