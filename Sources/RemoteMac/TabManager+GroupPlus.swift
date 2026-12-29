import CmuxSettings
import CmuxWorkspaces
import Foundation

extension TabManager {
    /// Fork: what a group's `+` does. In a followed group, the host makes the workspace and places it.
    func addWorkspaceWithPlus(inGroup groupID: UUID, placement: WorkspaceGroupNewPlacement) {
        if AppDelegate.shared?.startWorkspaceOnHost(inFollowedGroup: groupID, of: self) == true { return }
        _ = createWorkspaceInGroup(groupId: groupID, placement: placement)
    }
}
