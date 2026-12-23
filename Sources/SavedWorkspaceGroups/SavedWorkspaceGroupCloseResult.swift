import Foundation

/// What closing and saving a workspace group did.
struct SavedWorkspaceGroupCloseResult: Sendable {
    let groupId: UUID
    let closedWorkspaceCount: Int
    let closedWindow: Bool
    /// The agents that closing stopped.
    let stoppedAgents: [SavedWorkspaceGroupStoppedAgent]
}
