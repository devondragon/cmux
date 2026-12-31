import CMUXMobileCore
import CmuxTerminalSizing
import Foundation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What a test does while a laptop opens one of the host's workspaces, or waits for its list.
///
/// The laptop asks for a workspace's layout once before it opens the workspace. The layout coordinator
/// can ask again later, so each action runs only the first time.
@MainActor
final class RemoteMacTestLayoutHook {
    /// Answers the requests for a new workspace, in place of the host.
    var answerCreate: (@MainActor (MobileHostRPCRequest) async -> MobileHostRPCResult)?
    /// The workspaces whose layout the laptop asked for, once for each request. That is the first step of opening one.
    private(set) var layoutRequests: [String] = []
    /// The pane sizes that the laptop told the host, in order, by the ID of the host's terminal.
    private(set) var reportedSizes: [String: [CmuxTerminalSizing.TerminalGridSize]] = [:]
    private var actions: [String: @MainActor () async -> Void] = [:]
    private var listChange: (@MainActor (MobileSyncFetchResponse) async -> MobileSyncFetchResponse)?

    /// Runs the action before the host answers for this workspace.
    func whileOpening(_ workspace: Workspace, _ action: @escaping @MainActor () async -> Void) {
        actions[workspace.id.uuidString] = action
    }

    /// Runs the action between the moment when the host makes its next list and the moment when it sends it.
    /// What the host changes in the action reaches the laptop first.
    ///
    /// - Parameter change: Returns the list to send.
    func beforeTheNextListArrives(_ change: @escaping @MainActor (MobileSyncFetchResponse) async -> MobileSyncFetchResponse) {
        listChange = change
    }

    /// The host's answer to a request for its list, if a test waits for one.
    func lateList(for request: MobileHostRPCRequest) async -> MobileHostRPCResult? {
        guard request.method == "mobile.sync.fetch", let change = listChange else { return nil }
        listChange = nil
        let coder = MobileSyncFrameCoder()
        guard case .ok(let object) = TerminalController.shared.v2MobileSyncFetch(params: request.params),
              let object = object as? [String: Any],
              let list = try? coder.decode(MobileSyncFetchResponse.self, fromJSONObject: object) else { return nil }
        return (try? coder.jsonObject(from: await change(list))).map(MobileHostRPCResult.ok)
    }

    /// The answer to a request for a new workspace, if a test gives one.
    func createAnswer(for request: MobileHostRPCRequest) async -> MobileHostRPCResult? {
        request.method == "workspace.create" ? await answerCreate?(request) : nil
    }

    func run(for request: MobileHostRPCRequest) async {
        if let terminal = request.params["surface_id"] as? String,
           let columns = request.params["viewport_columns"] as? Int, let rows = request.params["viewport_rows"] as? Int {
            reportedSizes[terminal, default: []].append(CmuxTerminalSizing.TerminalGridSize(cols: columns, rows: rows))
        }
        guard request.method == "device.workspace.layout", let id = request.params["workspace_id"] as? String else { return }
        layoutRequests.append(id)
        await actions.removeValue(forKey: id)?()
    }
}
