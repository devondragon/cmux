public import Foundation

// Fork: DMX-5 stalled-agent badge.
/// Tracks how long each running agent has been silent.
///
/// An agent is busy while a tool call it started is still open, so a long
/// Bash command or subagent never counts as quiet. Leaving the running phase
/// forgets the entry, so the next turn starts with no open tool calls.
public struct AgentQuietClock: Sendable, Equatable {
    /// Identifies one agent on one surface.
    public struct Key: Hashable, Sendable {
        public let surfaceId: String
        public let agentKey: String

        public init(surfaceId: String, agentKey: String) {
            self.surfaceId = surfaceId
            self.agentKey = agentKey
        }
    }

    private struct Entry: Sendable, Equatable {
        var lastEventAt: Date
        var openToolCalls: Int
    }

    private var entriesByKey: [Key: Entry] = [:]

    public init() {}

    public var isEmpty: Bool { entriesByKey.isEmpty }

    /// Tracked agents, in no particular order.
    public var entries: [Key] { Array(entriesByKey.keys) }

    /// Records one agent event.
    ///
    /// - Parameters:
    ///   - isRunning: Whether the agent's combined phase is running after
    ///     this event. Any other phase forgets the entry.
    ///   - nativeEvent: The producer's hook event name, such as
    ///     `PreToolUse`. `nil` only refreshes the time.
    public mutating func record(
        surfaceId: String,
        agentKey: String,
        isRunning: Bool,
        nativeEvent: String?,
        at date: Date
    ) {
        let key = Key(surfaceId: surfaceId, agentKey: agentKey)
        guard isRunning else {
            entriesByKey[key] = nil
            return
        }
        var entry = entriesByKey[key] ?? Entry(lastEventAt: date, openToolCalls: 0)
        entry.lastEventAt = max(entry.lastEventAt, date)
        switch nativeEvent {
        case "PreToolUse":
            entry.openToolCalls += 1
        case "PostToolUse", "PostToolUseFailure":
            entry.openToolCalls = max(0, entry.openToolCalls - 1)
        default:
            break
        }
        entriesByKey[key] = entry
    }

    public mutating func remove(surfaceId: String, agentKey: String) {
        entriesByKey[Key(surfaceId: surfaceId, agentKey: agentKey)] = nil
    }

    public mutating func removeSurface(_ surfaceId: String) {
        entriesByKey = entriesByKey.filter { $0.key.surfaceId != surfaceId }
    }

    /// Seconds since the agent's last event, or `nil` when it is untracked or
    /// a tool call is still open.
    public func quietDuration(surfaceId: String, agentKey: String, now: Date) -> TimeInterval? {
        guard let entry = entriesByKey[Key(surfaceId: surfaceId, agentKey: agentKey)],
              entry.openToolCalls == 0 else { return nil }
        return max(0, now.timeIntervalSince(entry.lastEventAt))
    }
}
