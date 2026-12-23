/// Decides whether closing a tab would interrupt work.
struct SavedWorkspaceGroupBusyRule: Sendable {
    /// - Parameters:
    ///   - shellIsAtPrompt: The tab's shell reported that no command is running.
    ///   - isAsleep: The tab holds a hibernated agent.
    ///   - agentState: The tracked agent's state, or `nil` when the tab has no tracked agent.
    ///   - recordedAgentState: The state in the agent's hook record, if it has one. It
    ///     decides only when `agentState` is unknown.
    ///   - warnsOnClose: Whether closing the tab on its own would ask first.
    func isBusy(
        shellIsAtPrompt: Bool,
        isAsleep: Bool,
        agentState: AgentHibernationLifecycleState?,
        recordedAgentState: AgentHibernationLifecycleState?,
        warnsOnClose: Bool
    ) -> Bool {
        if isAsleep || shellIsAtPrompt { return false }
        switch agentState {
        case .running, .backgroundWorkPending:
            return true
        case .unknown:
            // An agent that just started or resumed reports this, also at its prompt.
            return recordedAgentState != .idle && recordedAgentState != .needsInput
        case .idle, .needsInput:
            return false
        case nil:
            return warnsOnClose
        }
    }
}
