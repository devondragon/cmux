import Foundation

/// The workspaces and groups in a set of windows, to compare a saved copy with.
struct SavedWorkspaceGroupOpenContents {
    private let stableIds: Set<UUID>
    private let groupIds: Set<UUID>

    /// Reads the windows that are open now.
    @MainActor
    init(managers: [TabManager]) {
        stableIds = Set(managers.flatMap(\.tabs).map(\.stableId))
        groupIds = Set(managers.flatMap(\.workspaceGroups).map(\.id))
    }

    /// Reads what a session file holds. It can leave out windows past its limit.
    init(session: AppSessionSnapshot) {
        let windows = session.windows.map(\.tabManager)
        stableIds = Set(windows.flatMap(\.workspaces).compactMap(\.stableId))
        groupIds = Set(windows.flatMap { $0.workspaceGroups ?? [] }.map(\.id))
    }

    /// The saved workspaces that are not in these windows. A workspace counts
    /// wherever it is, because it can leave its group.
    func missingIndices(of copy: SavedSidebarGroup) -> [Int] {
        let workspaces = copy.snapshot.tabManager.workspaces
        return workspaces.indices.filter { index in
            workspaces[index].stableId.map { !stableIds.contains($0) } ?? true
        }
    }

    /// Whether these windows have any of the group: a workspace, or the group
    /// itself if it was saved empty.
    func containsAny(of copy: SavedSidebarGroup) -> Bool {
        let workspaces = copy.snapshot.tabManager.workspaces
        guard !workspaces.isEmpty else { return groupIds.contains(copy.id) }
        return missingIndices(of: copy).count < workspaces.count
    }
}
