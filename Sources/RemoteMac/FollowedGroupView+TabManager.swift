import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation

extension FollowedGroupView {
    /// Fork: finds out where a host's workspaces are open on this Mac.
    ///
    /// - Parameters:
    ///   - group: The local group, or nil when there is none yet.
    ///   - record: What the group follows.
    ///   - manager: The window that has the group or will get it.
    ///   - managers: All windows.
    ///   - machine: The host in the catalog.
    ///   - list: What the host sent last.
    @MainActor
    init(
        of group: UUID?, following record: FollowedGroup, in manager: TabManager, among managers: [TabManager],
        machine: SurfaceMachineID, list: HostGroupList, catalog: SurfaceCatalog
    ) {
        let hostGroups = Dictionary(list.workspaces.map { ($0.id, $0.groupID) }, uniquingKeysWith: { first, _ in first })
        let followed = Dictionary(
            manager.workspaceGroups.compactMap { group in group.follows.map { (group.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var members: [String] = []
        var joinable: Set<String> = [], elsewhere: Set<String> = [], releasing: Set<String> = []
        for view in manager.hostViews(of: machine, in: catalog) {
            guard view.shows.count == 1, let id = view.shows.first else {
                elsewhere.formUnion(view.shows)
                continue
            }
            guard let current = view.workspace.groupId else {
                joinable.insert(id)
                continue
            }
            if current == group {
                members.append(id)
            } else if let other = followed[current], other.hostID == record.hostID, other.opened.contains(id),
                      let hostGroup = hostGroups[id], hostGroup != other.groupID {
                releasing.insert(id)
            } else {
                elsewhere.insert(id)
            }
        }
        for other in managers where other !== manager {
            for view in other.hostViews(of: machine, in: catalog) { elsewhere.formUnion(view.shows) }
        }
        self.init(members: members, joinable: joinable, elsewhere: elsewhere, releasing: releasing)
    }
}

extension TabManager {
    /// Fork: the workspaces of this window that show something of a paired host, in the window's order,
    /// with the IDs of the host's workspaces that each of them shows.
    ///
    /// A workspace shows more than one only after the user moved tabs between workspaces. It is then the
    /// user's own arrangement, and stands for none of them. Tabs in a Dock don't count.
    func hostViews(of machine: SurfaceMachineID, in catalog: SurfaceCatalog) -> [(workspace: Workspace, shows: Set<String>)] {
        // Restored tabs wait among the pending ones until the host is connected.
        let panes = catalog.projections.union(catalog.pendingRestoredProjections.projections)
            .filter { $0.resource.machine == machine }
        let byWorkspace = Dictionary(grouping: panes, by: \.workspaceID)
        return tabs.compactMap { workspace in
            let shown = (byWorkspace[workspace.id] ?? [])
                .filter { workspace.panels[$0.panelID] != nil }
                .compactMap(\.remoteWorkspaceID)
            return shown.isEmpty ? nil : (workspace, Set(shown))
        }
    }
}
