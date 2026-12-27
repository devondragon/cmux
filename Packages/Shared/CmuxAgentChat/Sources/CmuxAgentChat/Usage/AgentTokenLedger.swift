public import Foundation

// Fork: DMX-17 per-window token totals.
/// Counts the tokens agents produced in each window since it opened.
///
/// Each message id counts once and belongs to the first window that reports
/// it, so repeated lines, repeated reads, and resumed or forked transcripts
/// never count twice, even after that window closes. Messages from before a
/// window opened do not count for it.
///
/// ```swift
/// var ledger = AgentTokenLedger()
/// ledger.openWindow(windowID, at: Date())
/// ledger.record(sample.messages, windowID: windowID)
/// let output = ledger.totals(windowID: windowID)?.output
/// ```
public struct AgentTokenLedger: Sendable {
    /// How far back ``outputPerMinute(windowID:at:)`` looks, in seconds.
    public static let rateInterval: TimeInterval = 5 * 60

    private struct Entry {
        let windowID: UUID
        var timestamp: Date
        var counts: AgentUsageTokenCounts
    }

    private struct Window {
        let openedAt: Date
        var totals = AgentUsageTokenCounts.zero
        /// Messages that may still be inside the rate interval.
        var recentIDs: Set<String> = []
    }

    private var windows: [UUID: Window] = [:]
    private var entries: [String: Entry] = [:]

    /// Creates a ledger with no windows.
    public init() {}

    /// The windows being counted.
    public var windowIDs: Set<UUID> { Set(windows.keys) }

    /// How many message ids are remembered.
    var trackedMessageCount: Int { entries.count }

    /// Starts counting for a window. A window that is already open keeps its
    /// totals.
    ///
    /// - Parameters:
    ///   - windowID: The window.
    ///   - date: When it opened; older messages do not count for it.
    public mutating func openWindow(_ windowID: UUID, at date: Date) {
        guard windows[windowID] == nil else { return }
        windows[windowID] = Window(openedAt: date)
    }

    /// Drops a window's totals. Its message ids are remembered while another
    /// open window could still report them.
    ///
    /// - Parameter windowID: The window that closed.
    public mutating func closeWindow(_ windowID: UUID) {
        guard windows.removeValue(forKey: windowID) != nil else { return }
        guard let earliest = windows.values.map(\.openedAt).min() else {
            entries.removeAll()
            return
        }
        entries = entries.filter { $0.value.timestamp >= earliest }
    }

    /// Adds messages read from a transcript.
    ///
    /// - Parameters:
    ///   - messages: The messages, in any order, repeats allowed.
    ///   - windowID: The window whose agent wrote them. It may have closed
    ///     already; its messages are then remembered but not counted.
    ///   - previousWindowID: The window the agent was in before it moved to
    ///     `windowID`, if any. It gets messages from before `windowID` opened.
    public mutating func record(
        _ messages: [AgentUsageMessage],
        windowID: UUID,
        previousWindowID: UUID? = nil
    ) {
        let openedAt = windows[windowID]?.openedAt ?? windows.values.map(\.openedAt).min()
        let previous = previousWindowID.flatMap { id in windows[id].map { (id: id, openedAt: $0.openedAt) } }
        for message in messages {
            if let entry = entries[message.id] {
                // An older copy of an unfinished message has fewer output
                // tokens; it must not undo the final count.
                guard message.counts.output >= entry.counts.output, message.counts != entry.counts else { continue }
                entries[message.id]?.counts = message.counts
                entries[message.id]?.timestamp = message.timestamp
                add(message, replacing: entry.counts, to: entry.windowID)
            } else {
                let owner: UUID
                if let openedAt, message.timestamp >= openedAt {
                    owner = windowID
                } else if let previous, message.timestamp >= previous.openedAt {
                    owner = previous.id
                } else {
                    continue
                }
                entries[message.id] = Entry(windowID: owner, timestamp: message.timestamp, counts: message.counts)
                add(message, replacing: .zero, to: owner)
            }
        }
    }

    private mutating func add(
        _ message: AgentUsageMessage,
        replacing previous: AgentUsageTokenCounts,
        to windowID: UUID
    ) {
        // Changed in place: a local copy would copy every recent id each time.
        guard let totals = windows[windowID]?.totals else { return }
        windows[windowID]?.totals = totals - previous + message.counts
        windows[windowID]?.recentIDs.insert(message.id)
    }

    /// The tokens counted for a window.
    ///
    /// - Parameter windowID: The window.
    /// - Returns: The counts, or `nil` when the window is not open.
    public func totals(windowID: UUID) -> AgentUsageTokenCounts? {
        windows[windowID]?.totals
    }

    /// Output tokens per minute, averaged over the last five minutes.
    ///
    /// - Parameters:
    ///   - windowID: The window.
    ///   - now: The current time. It must not go backward between calls,
    ///     because messages older than the interval are forgotten.
    /// - Returns: `0` when nothing was produced in the interval, otherwise at
    ///   least `1`.
    public mutating func outputPerMinute(windowID: UUID, at now: Date) -> Int {
        guard var window = windows[windowID] else { return 0 }
        let cutoff = now.addingTimeInterval(-Self.rateInterval)
        window.recentIDs = window.recentIDs.filter { id in
            entries[id].map { $0.timestamp > cutoff } ?? false
        }
        windows[windowID] = window
        let output = window.recentIDs.reduce(0) { $0 + (entries[$1]?.counts.output ?? 0) }
        guard output > 0 else { return 0 }
        return max(1, Int((Double(output) / (Self.rateInterval / 60)).rounded()))
    }

    /// When the next message leaves the rate interval of any window, or `nil`
    /// when every rate is already zero.
    public func nextRateChange() -> Date? {
        windows.values
            .flatMap(\.recentIDs)
            .compactMap { entries[$0]?.timestamp }
            .min()?
            .addingTimeInterval(Self.rateInterval)
    }
}
