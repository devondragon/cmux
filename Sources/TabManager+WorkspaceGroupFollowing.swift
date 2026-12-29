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

    /// Lets a group that follows another Mac go on with its next workspace as the header when its header is
    /// about to leave it. Any other group ends then.
    func keepFollowedGroup(losing workspaceId: UUID) {
        guard workspaceGroups.contains(where: { $0.follows != nil && $0.liveAnchorWorkspaceId == workspaceId }) else { return }
        _ = handOverHeader(from: workspaceId)
    }
}
