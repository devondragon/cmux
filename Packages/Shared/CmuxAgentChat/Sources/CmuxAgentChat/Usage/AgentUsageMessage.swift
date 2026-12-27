public import Foundation

// Fork: DMX-17 per-message token counts for the sidebar total.
/// The token counts of one Claude message, as last written to a transcript.
public struct AgentUsageMessage: Sendable, Equatable {
    /// The API message id. A resumed or forked transcript repeats the ids of
    /// the messages it copied.
    public let id: String
    /// When the last line of the message was written.
    public let timestamp: Date
    /// The counts on the message's last line, which has the final output.
    public let counts: AgentUsageTokenCounts

    /// Creates a message record.
    ///
    /// - Parameters:
    ///   - id: The API message id.
    ///   - timestamp: When the message's last line was written.
    ///   - counts: The counts on that line.
    public init(id: String, timestamp: Date, counts: AgentUsageTokenCounts) {
        self.id = id
        self.timestamp = timestamp
        self.counts = counts
    }
}
