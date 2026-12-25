import Foundation

/// The workspaces and groups in the open windows, to compare a saved copy with.
struct SavedWorkspaceGroupOpenContents {
    private let stableIds: Set<UUID>
    private let groupIds: Set<UUID>

    /// Reads the windows that are open now.
    ///
    /// - Parameter blankStableIds: Workspaces that opened without their tabs,
    ///   which do not count as open.
    @MainActor
    init(managers: [TabManager], ignoring blankStableIds: Set<UUID>) {
        stableIds = Set(managers.flatMap(\.tabs).map(\.stableId)).subtracting(blankStableIds)
        groupIds = Set(managers.flatMap(\.workspaceGroups).map(\.id))
    }

    /// Whether the group itself is in these windows. Its workspaces can be
    /// there without it, after it was ungrouped.
    func hasGroup(_ id: UUID) -> Bool {
        groupIds.contains(id)
    }

    /// The saved workspaces that are not in these windows. A workspace counts
    /// wherever it is, because it can leave its group.
    func missingIndices(of copy: SavedSidebarGroup) -> [Int] {
        let workspaces = copy.snapshot.tabManager.workspaces
        return workspaces.indices.filter { index in
            workspaces[index].stableId.map { !stableIds.contains($0) } ?? true
        }
    }
}
