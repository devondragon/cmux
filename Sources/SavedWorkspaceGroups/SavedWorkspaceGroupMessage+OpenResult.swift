import Foundation

extension SavedWorkspaceGroupMessage {
    /// Describes what did not open, or returns `nil` when everything did.
    ///
    /// - Parameter requested: The groups the user chose, in list order.
    init?(openResult: SavedWorkspaceGroupOpenResult, requested: [(id: UUID, name: String)]) {
        let missing = openResult.missingWorkspaceTitles
        let notOpened = requested.filter { group in
            guard !openResult.openedGroupIds.contains(group.id) else { return false }
            // If workspaces failed, their titles already say why the group is not open.
            return missing.isEmpty || openResult.openOutsideGroupIds.contains(group.id)
        }
        guard !missing.isEmpty || !notOpened.isEmpty else { return nil }

        var sections: [String] = []
        if !missing.isEmpty {
            let list = missing.map { "• \($0)" }.joined(separator: "\n")
            sections.append(String(
                localized: "savedWorkspaceGroups.open.missingWorkspaces",
                defaultValue: "These workspaces are still saved, so you can try again:\n\(list)"
            ))
        }
        sections += notOpened.map { group in
            let name = group.name
            return openResult.openOutsideGroupIds.contains(group.id)
                ? String(
                    localized: "savedWorkspaceGroups.open.alreadyOpen",
                    defaultValue: "The workspaces of \"\(name)\" are already open outside the group. The group is still saved. To open it, close those workspaces first."
                )
                : String(
                    localized: "savedWorkspaceGroups.open.notOpened",
                    defaultValue: "\"\(name)\" didn't open. It is still saved. Try again."
                )
        }
        text = sections.joined(separator: "\n\n")

        if !missing.isEmpty {
            title = String(
                localized: "savedWorkspaceGroups.open.missingWorkspaces.title",
                defaultValue: "Some workspaces didn't open"
            )
        } else if notOpened.count == 1 {
            title = String(
                localized: "savedWorkspaceGroups.open.alreadyOpen.title",
                defaultValue: "\"\(notOpened[0].name)\" didn't open"
            )
        } else {
            title = String(
                localized: "savedWorkspaceGroups.open.severalAlreadyOpen.title",
                defaultValue: "Some saved groups didn't open"
            )
        }
    }
}
