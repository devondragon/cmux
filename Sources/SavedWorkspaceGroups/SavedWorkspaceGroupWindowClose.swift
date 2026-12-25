import Foundation

/// What closing a window by hand means for its saved groups, to ask about before it closes.
///
/// A group that ignores its copy does not count as saved here.
struct SavedWorkspaceGroupWindowClose: Sendable {
    /// Workspaces of the window's saved groups that go to Recently Closed,
    /// because the group cannot be saved with them. Empty for the last window,
    /// whose close quits the app.
    let unsavable: [(id: UUID, title: String)]
    /// Workspaces of the window's saved groups that go neither to the copy nor to
    /// Recently Closed, because no capture of a window has them. Empty for the last window.
    let unrecoverable: [(id: UUID, title: String)]
    let hasSavedGroups: Bool

    /// The workspaces of both lists.
    var workspaceIds: Set<UUID> { Set((unsavable + unrecoverable).map(\.id)) }

    /// Extra text for the Close Window dialog, or `nil`.
    var warning: String? {
        let lists = [
            (String(
                localized: "savedWorkspaceGroups.windowClose.unsavable",
                defaultValue: "These workspaces can't be saved with their group. They go to Recently Closed:"
            ), unsavable),
            (String(
                localized: "savedWorkspaceGroups.windowClose.unrecoverable",
                defaultValue: "These workspaces can't be saved and won't be in Recently Closed:"
            ), unrecoverable),
        ].filter { !$0.1.isEmpty }
        guard !lists.isEmpty else { return nil }
        return lists.map { heading, workspaces in
            ([heading] + workspaces.map { "• \($0.title)" }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
