import Foundation

extension SavedWorkspaceGroupMessage {
    /// Describes everything that did not open, or returns `nil` when nothing needs saying.
    ///
    /// A group that opened and only kept its saved copy needs no message.
    ///
    /// - Parameter requested: The groups the user chose, in list order.
    init?(openResult: SavedWorkspaceGroupOpenResult, requested: [(id: UUID, name: String)]) {
        let missing = openResult.missingWorkspaceTitles
        let alreadyOpen = requested.filter {
            openResult.keptGroupIds.contains($0.id) && !openResult.openedGroupIds.contains($0.id)
        }.map(\.name)
        guard !missing.isEmpty || !alreadyOpen.isEmpty else { return nil }

        var sections: [String] = []
        if !missing.isEmpty {
            let list = missing.map { "• \($0)" }.joined(separator: "\n")
            sections.append(String(
                localized: "savedWorkspaceGroups.open.missingWorkspaces",
                defaultValue: "These workspaces are still saved, so you can try again:\n\(list)"
            ))
        }
        sections += alreadyOpen.map { name in
            String(
                localized: "savedWorkspaceGroups.open.alreadyOpen",
                defaultValue: "The workspaces of \"\(name)\" are already open outside the group. The group is still saved. To open it, close those workspaces first."
            )
        }
        text = sections.joined(separator: "\n\n")

        if !missing.isEmpty {
            title = String(
                localized: "savedWorkspaceGroups.open.missingWorkspaces.title",
                defaultValue: "Some workspaces didn't open"
            )
        } else if alreadyOpen.count == 1 {
            title = String(
                localized: "savedWorkspaceGroups.open.alreadyOpen.title",
                defaultValue: "\"\(alreadyOpen[0])\" didn't open"
            )
        } else {
            title = String(
                localized: "savedWorkspaceGroups.open.severalAlreadyOpen.title",
                defaultValue: "Some saved groups didn't open"
            )
        }
    }
}
