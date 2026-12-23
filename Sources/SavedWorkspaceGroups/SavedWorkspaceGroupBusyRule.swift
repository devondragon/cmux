/// Decides whether closing a tab would interrupt work.
struct SavedWorkspaceGroupBusyRule: Sendable {
    /// - Parameters:
    ///   - shellIsAtPrompt: The tab's shell reported that no command is running.
    ///   - isAsleep: The tab holds a hibernated agent.
    ///   - agentState: The tracked agent's state, or `nil` when the tab has no tracked agent.
    ///   - warnsOnClose: Whether closing the tab on its own would ask first.
    func isBusy(
        shellIsAtPrompt: Bool,
        isAsleep: Bool,
        agentState: AgentHibernationLifecycleState?,
        warnsOnClose: Bool
    ) -> Bool {
        if isAsleep || shellIsAtPrompt { return false }
        switch agentState {
        case .running, .backgroundWorkPending, .unknown:
            return true
        case .idle, .needsInput:
            return false
        case nil:
            return warnsOnClose
        }
    }
}
