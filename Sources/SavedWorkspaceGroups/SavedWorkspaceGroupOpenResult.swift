import Foundation

/// What opening saved workspace groups did.
///
/// Check the first three fields, because a group can fail to open without an error:
///
/// - Only in ``openedGroupIds``: the group is open. Its saved copy is gone, or
///   remains because it has workspaces that ``missingWorkspaceTitles`` lists.
/// - In ``openedGroupIds`` and ``keptGroupIds``: the group opened and is also
///   still listed as saved. Opening it again is safe and adds nothing twice.
/// - Only in ``keptGroupIds``: the group did not open and is still saved.
///   ``openOutsideGroupIds`` says whether its workspaces are all open on their own.
/// - In neither: the group did not open and is still saved. The workspaces that
///   failed are in ``missingWorkspaceTitles``. The rest, if any, were already
///   open outside the group and are not listed.
struct SavedWorkspaceGroupOpenResult: Sendable {
    /// The requested groups that are open, including any that were open before.
    let openedGroupIds: [UUID]
    /// The workspaces that did not open, from all of the groups. They stay in
    /// the saved copies. A workspace that was closed after it opened, while its
    /// copy was being removed, stays there too but is not listed.
    let missingWorkspaceTitles: [String]
    /// The groups whose saved copy is still complete although no workspace
    /// failed to open: the app session could not be written or did not include
    /// the group, the copy could not be removed, the group itself is not open, or
    /// all of its workspaces were closed again while the session was written.
    let keptGroupIds: [UUID]
    /// The groups that did not open because all of their workspaces are already
    /// open without the group. A group that was saved empty is never one of them.
    let openOutsideGroupIds: [UUID]
}
