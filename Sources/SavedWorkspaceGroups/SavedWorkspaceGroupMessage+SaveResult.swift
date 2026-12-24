import Foundation

extension SavedWorkspaceGroupMessage {
    /// Names the workspaces that could not be saved, or returns `nil` when all were.
    init?(saveResult: SavedWorkspaceGroupSaveResult) {
        guard !saveResult.unsavableTitles.isEmpty else { return nil }
        title = String(
            localized: "savedWorkspaceGroups.save.unsavable.title",
            defaultValue: "Some workspaces weren't saved"
        )
        let heading = String(
            localized: "savedWorkspaceGroups.save.unsavable",
            defaultValue: "These can't be saved:"
        )
        text = ([heading] + saveResult.unsavableTitles.map { "• \($0)" }).joined(separator: "\n")
    }
}
