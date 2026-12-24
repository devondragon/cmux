import Foundation

/// What opening saved workspace groups did. Every group is still saved.
///
/// Check every field, because a group can fail to open without an error.
struct SavedWorkspaceGroupOpenResult: Sendable {
    /// The requested groups that are open, including any that were open before.
    let openedGroupIds: [UUID]
    /// The workspaces that did not open, from all of the groups. Opening the
    /// group again tries them again. A workspace that stayed closed because the
    /// user had closed it, or because the open group ignores its copy, is not listed.
    let missingWorkspaceTitles: [String]
    /// The groups that those workspaces belong to.
    let groupIdsWithMissingWorkspaces: Set<UUID>
    /// The groups that did not open because all of their workspaces are already
    /// open without the group. A group that was saved empty is never one of them.
    let openOutsideGroupIds: [UUID]
}
