import Foundation

/// What opening saved workspace groups did.
///
/// Check all three fields, because a group can fail to open without an error:
///
/// - Only in ``openedGroupIds``: the group is open. Its saved copy is gone, or
///   remains because it has workspaces that ``missingWorkspaceTitles`` lists.
/// - In ``openedGroupIds`` and ``keptGroupIds``: the group is open and is also
///   still listed as saved. Opening it again is safe and adds nothing twice.
/// - Only in ``keptGroupIds``: the group did not open and is still saved.
///   Usually it was ungrouped and its workspaces are all open on their own.
/// - In neither: none of its workspaces opened. They are all listed in
///   ``missingWorkspaceTitles``, and the group is still saved.
struct SavedWorkspaceGroupOpenResult: Sendable {
    /// The requested groups that are open, including any that were open before.
    let openedGroupIds: [UUID]
    /// The workspaces that did not open, from all of the groups. They stay in
    /// the saved copies. A workspace that was closed after it opened, while its
    /// copy was being removed, stays there too but is not listed.
    let missingWorkspaceTitles: [String]
    /// The groups whose saved copy is still complete although no workspace
    /// failed to open: the app session could not be written or did not include
    /// the group, the copy could not be removed, or the group itself is not open.
    let keptGroupIds: [UUID]
}
