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
        self.init(members: [])
    }
}

extension TabManager {
    /// Fork: the workspaces of this window that show something of a paired host, in the window's order,
    /// with the IDs of the host's workspaces that each of them shows.
    ///
    /// A workspace shows more than one only after the user moved tabs between workspaces. It is then the
    /// user's own arrangement, and stands for none of them.
    func hostViews(of machine: SurfaceMachineID, in catalog: SurfaceCatalog) -> [(workspace: Workspace, shows: Set<String>)] {
        []
    }
}
