public import Foundation

extension WorkspaceGroupDeletionConfirmation {
    /// Returns a copy that closes only some of its workspaces.
    ///
    /// Deleting a group with the copy leaves its other workspaces open and ungrouped.
    ///
    /// - Parameter workspaceIds: The workspaces that may close. Ids that are not
    ///   in ``memberWorkspaceIds`` are ignored.
    /// - Returns: The narrowed confirmation, in the same order.
    public func keepingOnly(_ workspaceIds: Set<UUID>) -> WorkspaceGroupDeletionConfirmation {
        WorkspaceGroupDeletionConfirmation(
            groupId: groupId,
            groupName: groupName,
            anchorWorkspaceId: anchorWorkspaceId,
            includesAnchorWorkspace: includesAnchorWorkspace && workspaceIds.contains(anchorWorkspaceId),
            memberWorkspaceIds: memberWorkspaceIds.filter { workspaceIds.contains($0) }
        )
    }
}
