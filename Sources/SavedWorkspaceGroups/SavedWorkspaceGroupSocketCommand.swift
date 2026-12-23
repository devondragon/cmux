import Foundation

/// A saved workspace group request from the control socket, with its parameters checked.
enum SavedWorkspaceGroupSocketCommand: Sendable {
    /// Without `force`, the group closes only if nothing would stop or be lost.
    case close(groupId: UUID, manager: TabManager, force: Bool)
    case list
    case open(savedGroup: String, destination: SavedWorkspaceGroupDestination, activate: Bool)
    case delete(savedGroup: String)
}
