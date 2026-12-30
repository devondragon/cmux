import CmuxControlSocket
import Foundation

/// Fork: a paired Mac can make a workspace in one of this Mac's groups.
extension TerminalController {
    /// Answers a paired Mac's `workspace.create` that has a `group_id`.
    func createWorkspaceForPairedMac(_ request: MobileHostRPCRequest) -> MobileHostRPCResult {
        mobileHostResult(createWorkspaceForPairedMac(params: request.params))
    }

    /// Makes a workspace in one of this Mac's groups, as `workspace.group.new_workspace` does.
    ///
    /// The placement and the directory are the group's own. The selection stays, whatever `focus` says.
    ///
    /// - Parameter params: The parameters of `workspace.create`, with a `group_id`.
    /// - Returns: The same answer as `workspace.create`, or an error. Nothing is made then.
    func createWorkspaceForPairedMac(params: [String: Any]) -> V2CallResult {
        guard let groupID = (params["group_id"] as? String).flatMap(UUID.init(uuidString:)) else {
            return .err(code: "invalid_params", message: "Missing or invalid group_id", data: nil)
        }
        let routing = ControlRoutingSelectors(
            hasWindowIDParam: false, windowID: nil, groupID: groupID, workspaceID: nil, surfaceID: nil, paneID: nil
        )
        let notFound = V2CallResult.err(
            code: "not_found", message: "Group not found", data: ["group_id": groupID.uuidString]
        )
        guard let manager = resolveTabManager(routing: routing),
              manager.workspaceGroups.contains(where: { $0.id == groupID }) else { return notFound }
        // Its workspaces are on a third Mac, so a new one here would not belong to it. Once the third Mac doesn't
        // have the group any more, new ones are local, as for everybody else.
        guard AppDelegate.shared?.hostWorkspaceStarter(inFollowedGroup: groupID, of: manager) == nil else {
            return .err(
                code: "invalid_state", message: "The group belongs to another Mac",
                data: ["group_id": groupID.uuidString]
            )
        }
        guard case let .created(workspaceID) = controlCreateWorkspaceInGroup(
            routing: routing, groupID: groupID, placementRaw: nil
        ) else { return notFound }
        let title = v2RawString(params, "title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { manager.setCustomTitle(tabId: workspaceID, title: title) }
        let answer = v2MobileWorkspaceList(
            params: ["workspace_id": workspaceID.uuidString], tabManager: manager,
            createdWorkspaceID: workspaceID.uuidString
        )
        // It is made, so no error may say otherwise. The laptop needs only its ID.
        if case .err = answer { return .ok(["created_workspace_id": workspaceID.uuidString]) }
        return answer
    }
}
