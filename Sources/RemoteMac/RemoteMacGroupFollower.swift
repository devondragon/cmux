import CmuxRemoteMac
import CmuxWorkspaces
import Foundation

/// Fork: opens groups of paired hosts.
@MainActor
final class RemoteMacGroupFollower {
    init(
        catalog: SurfaceCatalog, managers: @escaping @MainActor () -> [TabManager],
        windowLimit: Int = SessionPersistencePolicy.maxWorkspacesPerWindow
    ) {}

    func open(
        groupID: String, on host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager,
        progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void
    ) async throws -> RemoteMacGroupOpening {
        RemoteMacGroupOpening(groupID: nil, failed: [])
    }

    func show(
        workspaceID: String, on host: PairedHost, provider: DeviceSurfaceProvider, select: Bool
    ) async throws -> UUID {
        throw CancellationError()
    }
}
