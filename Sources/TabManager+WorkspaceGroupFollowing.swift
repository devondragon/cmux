import CmuxWorkspaces
import Foundation

// Fork: groups that follow a group on another Mac.
extension TabManager {
    func setFollowedGroup(groupId: UUID, _ follows: FollowedGroup?) {
        workspaceGrouping.setFollowedGroup(groupId: groupId, follows)
    }

    func arrangeMembers(groupId: UUID, order: [UUID]) {
        workspaceGrouping.arrangeMembers(groupId: groupId, order: order)
    }

    func handOverHeader(from workspaceId: UUID) -> Bool {
        workspaceGrouping.handOverHeader(from: workspaceId)
    }
}
