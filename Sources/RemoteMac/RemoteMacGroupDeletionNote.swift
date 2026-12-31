import CmuxSurfaceCatalogModel
import Foundation

/// Fork: what the Delete Group question says about work on other Macs, which goes on when the group closes here.
@MainActor
struct RemoteMacGroupDeletionNote {
    /// Nil when nothing of these workspaces goes on on another Mac.
    let text: String?

    /// - Parameters:
    ///   - workspaces: The workspaces that close.
    ///   - catalog: Knows what they show of other Macs.
    init(workspaces: [Workspace], catalog: SurfaceCatalog) {
        var machines: [SurfaceMachineID] = []
        for pane in workspaces.flatMap({ $0.surfaceProjectionRecordsForSession ?? [] }) {
            let machine = pane.resource.machine
            if machine.pairedHostID != nil, !machines.contains(machine),
               Self.isStillOpen(pane.remoteWorkspaceID, on: machine, catalog) { machines.append(machine) }
        }
        guard !machines.isEmpty else {
            text = nil
            return
        }
        let entries = catalog.pairedMacs?.entries ?? []
        var names: [String] = []
        for machine in machines {
            guard let entry = entries.first(where: { machine == .device($0.host.deviceInstance) }) else {
                // It isn't paired any more. Its work goes on all the same.
                text = String(
                    localized: "dialog.deleteGroup.message.remoteWork.unnamed",
                    defaultValue: "The remote workspaces keep running where they are."
                )
                return
            }
            if !names.contains(entry.host.profile.name) { names.append(entry.host.profile.name) }
        }
        let macs = names.formatted(.list(type: .and))
        text = String(
            localized: "dialog.deleteGroup.message.remoteWork",
            defaultValue: "The remote workspaces keep running on \(macs)."
        )
    }

    /// Whether the Mac has the workspace, as far as its last list says.
    private static func isStillOpen(
        _ workspaceID: String?, on machine: SurfaceMachineID, _ catalog: SurfaceCatalog
    ) -> Bool {
        guard let workspaceID, let provider = catalog.provider(for: machine) as? DeviceSurfaceProvider,
              provider.link.mirror.workspaces.hasState else { return true }
        return provider.link.mirror.workspaces.orderedRecords.contains { $0.id == workspaceID }
    }
}
