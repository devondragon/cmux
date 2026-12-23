import Foundation

/// What opening saved workspace groups did.
struct SavedWorkspaceGroupOpenResult: Sendable {
    /// The requested groups that are open now, including any that were open
    /// before. A group is left out when none of its workspaces opened.
    let openedGroupIds: [UUID]
    /// The workspaces that did not open. They stay in the saved copy.
    let missingWorkspaceTitles: [String]
}
