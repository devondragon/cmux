import CmuxWorkspaces

/// Why a workspace group was not saved, closed or changed on disk.
enum SavedWorkspaceGroupError: Error {
    case groupNotFound
    /// The group has workspaces, but none of them can be saved.
    case nothingToSave
    /// The group has no workspaces, and saving it would empty a copy that has some.
    /// Only Save Group throws it.
    case groupIsEmpty
    case tooManyWorkspaces(limit: Int)
    /// A workspace, or its Dock, has more tabs than a snapshot holds.
    case tooManyTabs(limit: Int)
    /// Closing would interrupt or lose something, and the caller did not confirm.
    case needsConfirmation(SavedWorkspaceGroupCloseReview)
    /// The group kept changing while it was being saved, so nothing closed.
    case changedWhileSaving
    /// Another action is saving, opening, closing or deleting the group.
    case alreadyInProgress
    case storage(SavedWorkspaceGroupStoreError)
}
