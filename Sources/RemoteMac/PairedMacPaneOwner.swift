import CmuxSurfaceCatalogModel

/// Fork: what the surface catalog, its panes and New Workspace ask of the paired Macs.
@MainActor
protocol PairedMacPaneOwner: AnyObject {
    /// Panes of other Macs came back, from the last session, a closed item or a saved group.
    ///
    /// This is called while they are being restored, so their workspace may not be in a window yet.
    func panesWereRestored()

    /// Connects because the user clicked Retry in a pane, and shows in it when that can't help.
    ///
    /// - Returns: False when the machine isn't named like a paired Mac. Nothing happens then.
    func retry(_ machine: SurfaceMachineID, in status: DeviceTerminalAttachmentStatus) -> Bool

    /// Makes the new workspaces of followed groups.
    var groupWorkspaces: RemoteMacGroupWorkspaceStarter { get }

    /// The paired Macs, for their names.
    var entries: [RemoteMacHosts.Entry] { get }

    /// Runs the work while nothing else opens or closes something because of these paired Macs, and then looks at
    /// what it changed.
    ///
    /// - Parameter hostIDs: As in `FollowedGroup.hostID`.
    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value
}
