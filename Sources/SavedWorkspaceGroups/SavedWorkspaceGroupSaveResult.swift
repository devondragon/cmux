import Foundation

/// What Save Group saved.
struct SavedWorkspaceGroupSaveResult: Sendable {
    let groupId: UUID
    /// How many workspaces the copy has now, including earlier ones that stay in it.
    let savedWorkspaceCount: Int
    /// The titles of the group's open workspaces that cannot be saved, in sidebar
    /// order. An earlier version of one can be in the copy.
    let unsavableTitles: [String]
}
