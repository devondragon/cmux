import CMUXAgentLaunch
import Foundation

/// The Claude background sessions that terminals in one saved workspace were
/// viewing through `claude attach`, or will reattach when it opens.
///
/// Claude's daemon runs such a session. Another terminal that recorded the same
/// session must not sleep, because waking it would resume the session as a
/// second writer.
struct SavedWorkspaceGroupViewedClaudeSessions: Sendable {
    /// Lowercased session ids, short job ids and names.
    private let references: Set<String>

    init(
        terminals: [SessionTerminalPanelSnapshot],
        reattached: [ClaudeBackgroundSessionRegistration]
    ) {
        var references = Set(reattached.map { Self.normalized($0.sessionID) })
        for terminal in terminals {
            guard let viewer = terminal.claudeBackgroundViewer else { continue }
            references.insert(Self.normalized(viewer.reference))
            // A viewer attached by name identifies its session only through
            // the agent recorded in the same terminal.
            if let agent = terminal.agent, agent.kind == .claude {
                references.insert(Self.normalized(agent.sessionId))
            }
            if let binding = terminal.resumeBinding, binding.isAgentHookBinding,
               binding.kind.map(Self.normalized) == "claude",
               let sessionId = binding.checkpointId {
                references.insert(Self.normalized(sessionId))
            }
        }
        references.remove("")
        self.references = references
    }

    /// Matches full ids, and id prefixes of at least eight characters, as
    /// `ClaudeBackgroundSessionRegistry` does.
    func contains(_ agent: SessionRestorableAgentSnapshot) -> Bool {
        guard agent.kind == .claude else { return false }
        let sessionId = Self.normalized(agent.sessionId)
        return references.contains { reference in
            sessionId == reference || (reference.count >= 8 && sessionId.hasPrefix(reference))
        }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
