import Foundation

/// What the caller has already accepted when it closes a group.
enum SavedWorkspaceGroupCloseApproval: Equatable, Sendable {
    /// Nothing. The close stops if anything needs confirmation.
    case none
    /// The user confirmed this review. Anything it does not name stops the close.
    case reviewed(SavedWorkspaceGroupCloseReview)
    /// Everything, including work that starts later. A workspace that joins the
    /// group while it is being saved still stays open.
    case force

    /// Whether everything `review` would interrupt or lose has been accepted.
    ///
    /// Tabs and workspaces are compared by id, because titles change while agents run.
    func covers(_ review: SavedWorkspaceGroupCloseReview) -> Bool {
        switch self {
        case .none:
            return !review.needsConfirmation
        case .reviewed(let approved):
            let busyPanelIds = Set(approved.busy.map(\.panelId))
            let unsavableIds = Set(approved.unsavable.map(\.workspaceId))
            return review.busy.allSatisfy { busyPanelIds.contains($0.panelId) }
                && review.unsavable.allSatisfy { unsavableIds.contains($0.workspaceId) }
        case .force:
            return true
        }
    }
}
