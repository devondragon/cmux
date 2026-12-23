import Foundation

extension SavedWorkspaceGroupMessage {
    /// Describes what did not open and what is still saved, or returns `nil`
    /// when every group opened and left the saved list.
    ///
    /// - Parameter requested: The groups the user chose, in list order.
    init?(openResult: SavedWorkspaceGroupOpenResult, requested: [(id: UUID, name: String)]) {
        let missing = openResult.missingWorkspaceTitles
        let kept = requested.filter { openResult.keptGroupIds.contains($0.id) }
        let alreadyOpen = kept.filter { !openResult.openedGroupIds.contains($0.id) }.map(\.name)
        let stillListed = kept.filter { openResult.openedGroupIds.contains($0.id) }.map(\.name)
        guard !missing.isEmpty || !kept.isEmpty else { return nil }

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
        sections += stillListed.map { name in
            String(
                localized: "savedWorkspaceGroups.open.stillListed",
                defaultValue: "\"\(name)\" is open, but it is still in the saved list. Opening it again adds nothing twice."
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
        } else if !alreadyOpen.isEmpty {
            title = String(
                localized: "savedWorkspaceGroups.open.severalAlreadyOpen.title",
                defaultValue: "Some saved groups didn't open"
            )
        } else if stillListed.count == 1 {
            title = String(
                localized: "savedWorkspaceGroups.open.stillListed.title",
                defaultValue: "\"\(stillListed[0])\" is still in the saved list"
            )
        } else {
            title = String(
                localized: "savedWorkspaceGroups.open.severalStillListed.title",
                defaultValue: "Some groups are still in the saved list"
            )
        }
    }
}
