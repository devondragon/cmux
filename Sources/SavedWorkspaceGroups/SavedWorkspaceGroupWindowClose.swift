import Foundation

/// What closing a window by hand means for its saved groups, to ask about before it closes.
///
/// A group that ignores its copy does not count as saved here.
struct SavedWorkspaceGroupWindowClose: Sendable {
    /// Workspaces of the window's saved groups that cannot be saved. Empty for the last window, whose close quits the app.
    let unsavable: [(id: UUID, title: String)]
    let hasSavedGroups: Bool

    /// Extra text for the Close Window dialog, or `nil`.
    var warning: String? {
        guard !unsavable.isEmpty else { return nil }
        let heading = String(
            localized: "savedWorkspaceGroups.windowClose.unsavable",
            defaultValue: "These workspaces can't be saved with their group. They go to Recently Closed:"
        )
        return ([heading] + unsavable.map { "• \($0.title)" }).joined(separator: "\n")
    }
}
