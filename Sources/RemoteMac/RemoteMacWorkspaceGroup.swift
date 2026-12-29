import CMUXMobileCore

/// Fork: a workspace group on a paired host.
struct RemoteMacWorkspaceGroup: Identifiable, Equatable {
    let id: String
    let name: String

    /// Finds the group of each workspace that is in one, by the workspace's ID.
    static func byWorkspace(
        _ workspaces: [WorkspaceSyncRecord], groups: [GroupSyncRecord]
    ) -> [String: RemoteMacWorkspaceGroup] {
        [:]
    }
}
