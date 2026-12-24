import CmuxWorkspaces

/// Why a workspace group was not saved, closed or changed on disk.
enum SavedWorkspaceGroupError: Error {
    case groupNotFound
    /// The group has workspaces, but none of them can be saved. Or it has none,
    /// and saving it would empty a copy that has some.
    case nothingToSave
    case tooManyWorkspaces(limit: Int)
    /// A workspace, or its Dock, has more tabs than a snapshot holds.
    case tooManyTabs(limit: Int)
    /// Closing would interrupt or lose something, and the caller did not confirm.
    case needsConfirmation(SavedWorkspaceGroupCloseReview)
    /// The group kept changing while it was being saved, so nothing closed.
    case changedWhileSaving
    /// The group is already being closed or opened.
    case alreadyInProgress
    case storage(SavedWorkspaceGroupStoreError)
}
