import CmuxSurfaceCatalogModel

extension [SurfaceProjectionRecord] {
    /// Fork: the workspaces of a paired host that these panes show.
    ///
    /// - Parameter hostID: The host, as in `FollowedGroup.hostID`.
    func hostWorkspaces(on hostID: String) -> Set<String> {
        Set(filter { $0.resource.machine.pairedHostID?.hex == hostID }.compactMap(\.remoteWorkspaceID))
    }
}
