import Foundation

/// A saved workspace group request from the control socket, with its parameters checked.
enum SavedWorkspaceGroupSocketCommand: Sendable {
    case save(groupId: UUID, manager: TabManager)
    /// Without `force`, the group closes only if nothing would stop or be lost.
    /// `callerPanelId` is the terminal that the request came from, if it named one.
    case close(groupId: UUID, manager: TabManager, force: Bool, callerPanelId: UUID?)
    case list
    case open(savedGroup: String, destination: SavedWorkspaceGroupDestination, activate: Bool)
    case delete(savedGroup: String)
}
