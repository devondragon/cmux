import Foundation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What a test does while a laptop opens one of the host's workspaces.
///
/// The laptop asks for a workspace's layout once before it opens the workspace. The layout coordinator
/// can ask again later, so each action runs only the first time.
@MainActor
final class RemoteMacTestLayoutHook {
    private var actions: [String: @MainActor () async -> Void] = [:]

    /// Runs the action before the host answers for this workspace.
    func whileOpening(_ workspace: Workspace, _ action: @escaping @MainActor () async -> Void) {
        actions[workspace.id.uuidString] = action
    }

    func run(for request: MobileHostRPCRequest) async {
        guard request.method == "device.workspace.layout", let id = request.params["workspace_id"] as? String else { return }
        await actions.removeValue(forKey: id)?()
    }
}
