import Foundation

/// What closing a workspace group would interrupt or lose.
struct SavedWorkspaceGroupCloseReview: Equatable, Sendable {
    /// A tab with work in progress.
    struct Item: Equatable, Sendable {
        let workspaceId: UUID
        let panelId: UUID
        let workspaceTitle: String
        let tabTitle: String
    }

    /// A workspace that closes with the group without being saved. An earlier
    /// version of it can be in the copy.
    struct UnsavableWorkspace: Equatable, Sendable {
        let workspaceId: UUID
        let title: String
    }

    let groupId: UUID
    let groupName: String
    /// Every workspace in the group, including those that cannot be saved.
    let workspaceCount: Int
    let busy: [Item]
    let unsavable: [UnsavableWorkspace]

    var needsConfirmation: Bool { !busy.isEmpty || !unsavable.isEmpty }
}
