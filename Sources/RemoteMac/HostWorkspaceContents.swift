import CmuxSurfaceCatalogModel
import Foundation

/// Fork: what a workspace here has of one paired host, and whether it is the view of one of the host's workspaces.
///
/// A view can have tabs of this Mac too, and a workspace of the user can have a tab of the host. Their tabs look the
/// same, so what a workspace was opened as decides. Without that, it is a view only if it has nothing but tabs of
/// one host workspace. The layout coordinator then gives it all of that workspace's tabs as well. In doubt it is the
/// user's own workspace, which nothing may move, close or take for the host's.
struct HostWorkspaceContents: Equatable {
    /// The host's workspaces of which there is a tab. A Dock doesn't count.
    let shows: Set<String>
    /// The host's workspace that it is the view of, or nil when it is the user's own.
    let view: String?
    /// The host's workspace that it was opened as, if a tab of that is still there. ``view`` is nil all the same once
    /// the user moved tabs of another one here too. It is then their own arrangement, but has a place already.
    let origin: String?

    /// - Parameters:
    ///   - hostID: The host, as in `FollowedGroup.hostID`.
    ///   - records: The workspace's tabs of other Macs.
    ///   - panels: All of its tabs, without the Dock.
    ///   - reserved: The tabs whose terminal the host is still making.
    ///   - reference: What it was opened as.
    init(
        on hostID: String, records: [SurfaceProjectionRecord], panels: Set<UUID>, reserved: Set<UUID> = [],
        openedAs reference: HostWorkspaceReference?
    ) {
        var tabs: [UUID: String] = [:]
        for record in records where panels.contains(record.panelID) && record.resource.machine.pairedHostID?.hex == hostID {
            tabs[record.panelID] = record.remoteWorkspaceID
        }
        shows = Set(tabs.values)
        origin = reference.flatMap { $0.hostID == hostID && tabs.values.contains($0.workspaceID) ? $0.workspaceID : nil }
        let hasOtherTabs = !panels.subtracting(reserved).allSatisfy { tabs[$0] != nil }
        view = shows.count == 1 && (origin != nil || !hasOtherTabs) ? shows.first : nil
    }
}

extension Workspace {
    /// Fork: what this workspace has of a paired host. ``TabManager/hostViews(of:in:)`` is faster for many.
    func hostContents(on hostID: String) -> HostWorkspaceContents {
        HostWorkspaceContents(
            on: hostID, records: surfaceProjectionRecordsForSession ?? [], panels: Set(panels.keys),
            reserved: Set(cloudPendingCreations.values.filter { $0.machine.pairedHostID?.hex == hostID }.map(\.panelID)),
            openedAs: cloudBindingState.viewedHostWorkspace
        )
    }
}

extension Workspace {
    /// Fork: whether the name of this workspace is also the name of that one on another machine. A paired Mac takes
    /// a workspace's name only from its view here. The catalog also guesses which one a workspace of the user with a
    /// tab of the host stands for, and must not rename it there. It is always true for other machines.
    func givesItsName(to remoteWorkspaceID: String, on machine: SurfaceMachineID) -> Bool {
        guard let hostID = machine.pairedHostID?.hex else { return true }
        let view = HostWorkspaceReference(hostID: hostID, workspaceID: remoteWorkspaceID)
        return cloudBindingState.viewedHostWorkspace == view || hostContents(on: hostID).view == remoteWorkspaceID
    }
}

extension SessionWorkspaceSnapshot {
    /// Fork: what this workspace has of a paired host.
    func hostContents(on hostID: String) -> HostWorkspaceContents {
        HostWorkspaceContents(
            on: hostID, records: surfaceProjections ?? [], panels: Set(panels.map(\.id)), openedAs: viewedHostWorkspace
        )
    }
}
