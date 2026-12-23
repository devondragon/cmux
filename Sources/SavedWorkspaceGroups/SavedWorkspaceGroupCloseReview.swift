import Foundation

/// What closing a workspace group would interrupt or lose.
struct SavedWorkspaceGroupCloseReview: Equatable, Sendable {
    /// A tab with work in progress.
    struct Item: Equatable, Sendable {
        let workspaceTitle: String
        let tabTitle: String
    }

    let groupId: UUID
    let groupName: String
    /// Every workspace in the group, including those that cannot be saved.
    let workspaceCount: Int
    let busy: [Item]
    /// Workspaces that close with the group and do not come back.
    let unsavableWorkspaceTitles: [String]

    var needsConfirmation: Bool { !busy.isEmpty || !unsavableWorkspaceTitles.isEmpty }
}
