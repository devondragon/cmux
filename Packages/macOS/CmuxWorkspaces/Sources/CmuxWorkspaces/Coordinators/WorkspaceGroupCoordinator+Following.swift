public import Foundation

// Fork: groups that follow a group on another Mac.
extension WorkspaceGroupCoordinator {
    public func setFollowedGroup(groupId: UUID, _ follows: FollowedGroup?) {}
    public func arrangeMembers(groupId: UUID, order: [UUID]) {}
    public func handOverHeader(from workspaceId: UUID) -> Bool { false }
}
