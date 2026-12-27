// Fork: DMX-17 per-message token counts for the sidebar total.
/// The result of one transcript read by ``AgentUsageSampler``.
public struct AgentUsageSample: Sendable, Equatable {
    /// The session's usage so far, or `nil` when there is nothing to report.
    public let snapshot: AgentUsageSnapshot?
    /// The Claude messages written since the previous read, from the main
    /// transcript and its subagents. A message still being written is
    /// reported again with higher counts, and a transcript read from the
    /// start again repeats all of its messages; ``AgentTokenLedger`` counts
    /// each id once.
    public let messages: [AgentUsageMessage]

    /// Creates a sample.
    ///
    /// - Parameters:
    ///   - snapshot: The session's usage so far.
    ///   - messages: The messages written since the previous read.
    public init(snapshot: AgentUsageSnapshot?, messages: [AgentUsageMessage]) {
        self.snapshot = snapshot
        self.messages = messages
    }
}
