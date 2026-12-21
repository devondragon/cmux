public import Foundation

// Fork: DMX-5 stalled-agent badge.
/// Tracks how long each running agent has been silent.
///
/// An agent is busy while a tool call it started is still open, so a long
/// Bash command or subagent never counts as quiet. Tool calls are tracked by
/// their native ID, because one tool start can reach the journal more than
/// once (the hook, and Feed telemetry that drops the ID). A tool event without
/// an ID only refreshes the time: counting it would leave a call open forever.
/// A new prompt or session forgets open tool calls, since an interrupted turn
/// (Esc) ends without a tool end or Stop.
/// A permission prompt pauses the clock and keeps the open tool calls,
/// since an approved command keeps running after it. Ending the turn
/// (``remove(surfaceId:agentKey:)``) forgets the entry.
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

    /// The agent's state after an event.
    public enum State: Sendable, Equatable {
        /// Working on a turn: the clock runs.
        case running
        /// Waiting on the user (permission, question, plan): the clock pauses.
        case waiting
    }

    private struct Entry: Sendable, Equatable {
        var lastEventAt: Date
        var state: State
        var openToolCallIds: Set<String> = []
    }

    private var entriesByKey: [Key: Entry] = [:]

    public init() {}

    public var isEmpty: Bool { entriesByKey.isEmpty }

    /// Tracked agents, in no particular order.
    public var entries: [Key] { Array(entriesByKey.keys) }

    /// Records one agent event.
    ///
    /// - Parameters:
    ///   - nativeEvent: The producer's hook event name, such as
    ///     `PreToolUse`. Other names, or `nil`, only refresh the time.
    ///   - toolCallId: The native tool-call ID, when the event has one.
    public mutating func record(
        surfaceId: String,
        agentKey: String,
        state: State,
        nativeEvent: String?,
        toolCallId: String?,
        at date: Date
    ) {
        let key = Key(surfaceId: surfaceId, agentKey: agentKey)
        var entry = entriesByKey[key] ?? Entry(lastEventAt: date, state: state)
        entry.lastEventAt = max(entry.lastEventAt, date)
        entry.state = state
        if nativeEvent == "UserPromptSubmit" || nativeEvent == "SessionStart" {
            entry.openToolCallIds.removeAll()
        }
        if let id = toolCallId, !id.isEmpty {
            switch nativeEvent {
            case "PreToolUse":
                entry.openToolCallIds.insert(id)
            case "PostToolUse", "PostToolUseFailure":
                entry.openToolCallIds.remove(id)
            default:
                break
            }
        }
        entriesByKey[key] = entry
    }

    public mutating func remove(surfaceId: String, agentKey: String) {
        entriesByKey[Key(surfaceId: surfaceId, agentKey: agentKey)] = nil
    }

    public mutating func removeSurface(_ surfaceId: String) {
        entriesByKey = entriesByKey.filter { $0.key.surfaceId != surfaceId }
    }

    /// Seconds since the agent's last event, or `nil` when it is untracked,
    /// waiting on the user, or has a tool call open.
    public func quietDuration(surfaceId: String, agentKey: String, now: Date) -> TimeInterval? {
        guard let entry = entriesByKey[Key(surfaceId: surfaceId, agentKey: agentKey)],
              entry.state == .running,
              entry.openToolCallIds.isEmpty else { return nil }
        return max(0, now.timeIntervalSince(entry.lastEventAt))
    }
}
