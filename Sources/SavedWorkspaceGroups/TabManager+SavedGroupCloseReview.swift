import CmuxWorkspaces
import Foundation

extension TabManager {
    /// Describes what closing the confirmation's workspaces would interrupt or lose.
    ///
    /// - Parameters:
    ///   - agentIndex: Supplies the recorded state of agents that the app knows nothing
    ///     or only `unknown` about. Load it for the decision.
    ///   - callerPanelId: The terminal whose own command asked for the close, if any.
    func savedGroupCloseReview(
        of confirmation: WorkspaceGroupDeletionConfirmation,
        agentIndex: RestorableAgentSessionIndex?,
        callerPanelId: UUID? = nil
    ) -> SavedWorkspaceGroupCloseReview {
        let members = savedGroupMembers(of: confirmation)
        return SavedWorkspaceGroupCloseReview(
            groupId: confirmation.groupId,
            groupName: confirmation.groupName,
            workspaceCount: members.count,
            busy: members.flatMap { $0.savedGroupBusyTabs(agentIndex: agentIndex, callerPanelId: callerPanelId) },
            unsavable: members.filter { !$0.canBeSavedWithGroup }.map {
                SavedWorkspaceGroupCloseReview.UnsavableWorkspace(workspaceId: $0.id, title: $0.title)
            }
        )
    }

    /// The confirmation's workspaces in sidebar order. The confirmation itself lists the anchor first.
    func savedGroupMembers(of confirmation: WorkspaceGroupDeletionConfirmation) -> [Workspace] {
        let ids = Set(confirmation.memberWorkspaceIds)
        return tabs.filter { ids.contains($0.id) }
    }
}
