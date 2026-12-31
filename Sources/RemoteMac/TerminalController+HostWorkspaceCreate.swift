import CmuxControlSocket
import CmuxRemoteMac
import Foundation

/// Fork: `workspace.create` with a group, and `workspace.group.new_workspace`, for a group that follows a paired
/// host. The host makes the workspace, and the answer has the one that shows it here.
extension TerminalController {
    /// A command that is ready to go to the host.
    private struct HostWorkspaceCommand: Sendable {
        let starter: RemoteMacGroupWorkspaceStarter
        let groupID: UUID
        let manager: TabManager
        let title: String?
        let selects: Bool
        let isCreate: Bool
    }

    private enum HostWorkspacePreparation: Sendable {
        /// The group's new workspaces are local, or there is no such group. The usual handler answers.
        case local
        case refused(ControlCallResult)
        case ready(HostWorkspaceCommand)
    }

    /// What a request may have. Everything else is refused, because the host takes only a title from a paired
    /// Mac, and a script has to hear that its command or directory would be lost.
    private nonisolated static let hostWorkspaceParameters: Set<String> = [
        "group_id", "title", "focus",
        // These only find the window.
        "window_id", "workspace_id", "surface_id", "terminal_id", "tab_id", "pane_id",
    ]

    /// How the command line names a parameter, where that differs.
    private nonisolated static let hostWorkspaceOptionNames = [
        "group_placement": "placement", "working_directory": "cwd", "initial_command": "command",
        "initial_input": "command", "initial_env": "env", "workspace_env": "env",
        "group_reference_workspace_id": "reference", "reference_workspace_id": "reference",
    ]

    /// Answers the request if its group follows a host. The connection waits without holding a thread.
    ///
    /// - Returns: Nil when the usual handler has to answer.
    nonisolated func hostWorkspaceResponse(_ request: ControlRequest) async throws -> String? {
        guard Self.canNameFollowedGroup(request) else { return nil }
        switch try await v2MainAsync({ self.prepareHostWorkspace(request) }) {
        case .local: return nil
        case .refused(let result): return Self.v2Encoder.response(id: request.id, result)
        case .ready(let command):
            return v2Result(id: request.id?.foundationObject, await makeHostWorkspace(command))
        }
    }

    /// The same for callers inside the app that wait on their own thread, such as a custom sidebar's button.
    ///
    /// - Returns: Nil when the usual handler has to answer.
    nonisolated func hostWorkspaceResponseBlocking(_ request: ControlRequest) -> String? {
        guard Self.canNameFollowedGroup(request) else { return nil }
        let id = request.id?.foundationObject
        switch v2MainSync({ self.prepareHostWorkspace(request) }) {
        case .local: return nil
        case .refused(let result): return Self.v2Encoder.response(id: request.id, result)
        case .ready(let command):
            guard !Thread.isMainThread else {
                return v2Error(
                    id: id, code: "invalid_dispatch",
                    message: "\(request.method) must run off the main thread for a group on another Mac"
                )
            }
            // The starter has the real time limit.
            return v2AsyncResultCall(id: id, timeoutSeconds: 40) { await self.makeHostWorkspace(command) }
        }
    }

    private nonisolated static func canNameFollowedGroup(_ request: ControlRequest) -> Bool {
        request.method == "workspace.group.new_workspace"
            || request.method == "workspace.create" && request.params["group_id"] != nil
    }

    private func prepareHostWorkspace(_ request: ControlRequest) -> HostWorkspacePreparation {
        // The relay's policy has neither method. This is the second check, as for saved groups.
        if let relayError = controlRemoteRelayDispatchError(method: request.method, params: request.params) {
            return .refused(relayError)
        }
        v2RefreshKnownRefs()
        let params = request.params.mapValues(\.foundationObject)
        guard let groupID = v2UUID(params, "group_id"), let manager = v2ResolveTabManager(params: params),
              let starter = AppDelegate.shared?.hostWorkspaceStarter(inFollowedGroup: groupID, of: manager) else {
            return .local
        }
        let unsupported = params.keys
            .filter { !Self.hostWorkspaceParameters.contains($0) && v2HasNonNullParam(params, $0) }.sorted()
        guard unsupported.isEmpty else {
            let options = Set(unsupported.map { Self.hostWorkspaceOptionNames[$0] ?? $0 }).sorted().joined(separator: ", ")
            return .refused(.err(
                code: "invalid_params",
                message: String(
                    localized: "socket.newWorkspace.unsupportedOnHost",
                    defaultValue: "This group follows another Mac, which makes the workspace. These options aren't supported there: \(options)"
                ),
                data: .object(["unsupported_params": .array(unsupported.map { .string($0) })])
            ))
        }
        return .ready(HostWorkspaceCommand(
            starter: starter, groupID: groupID, manager: manager,
            title: v2OptionalTrimmedRawString(params, "title"),
            selects: v2FocusAllowed(requested: v2Bool(params, "focus") ?? false),
            isCreate: request.method == "workspace.create"
        ))
    }

    private func makeHostWorkspace(_ command: HostWorkspaceCommand) async -> V2CallResult {
        let notFound = V2CallResult.err(
            code: "not_found", message: "Group not found", data: ["group_id": command.groupID.uuidString]
        )
        let id: UUID
        do {
            id = try await command.starter.create(
                inFollowedGroup: command.groupID, of: command.manager, title: command.title, select: command.selects
            )
        } catch let error as RemoteMacGroupWorkspaceError {
            return .err(
                code: error.code, message: error.localizedDescription, data: ["group_id": command.groupID.uuidString]
            )
        } catch {
            return notFound
        }
        externalTopologyDidChange()
        guard command.isCreate, let workspace = Workspace.liveWorkspace(id: id) else {
            return .ok([
                "group_id": command.groupID.uuidString, "workspace_id": id.uuidString,
                "workspace_ref": v2Ref(kind: .workspace, uuid: id),
            ])
        }
        return workspaceCreateResult(
            workspace: workspace, windowID: v2ResolveWindowId(tabManager: workspace.owningTabManager)
        )
    }
}
