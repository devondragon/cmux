import CMUXMobileCore
import Foundation

/// Fork: a workspace group on a paired host.
struct RemoteMacWorkspaceGroup: Identifiable, Equatable {
    let id: String
    let name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Nil when the name has nothing to see, because it would make an empty heading.
    private init?(_ record: GroupSyncRecord) {
        let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Also counts the invisible formatting characters.
        guard name.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.whitespacesAndNewlines).inverted) != nil
        else { return nil }
        self.init(id: record.id, name: name)
    }

    /// Finds the group of each workspace that is in one, by the workspace's ID.
    ///
    /// The host sends its workspaces and its groups separately, so a workspace's group can be unknown.
    /// Such a workspace isn't in the result.
    static func byWorkspace(
        _ workspaces: [WorkspaceSyncRecord], groups: [GroupSyncRecord]
    ) -> [String: RemoteMacWorkspaceGroup] {
        let known = groups.reduce(into: [:]) { $0[$1.id] = RemoteMacWorkspaceGroup($1) }
        return workspaces.reduce(into: [:]) { result, workspace in
            result[workspace.id] = workspace.groupID.flatMap { known[$0] }
        }
    }
}
