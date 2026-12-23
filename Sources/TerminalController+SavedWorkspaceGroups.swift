import CmuxControlSocket
import Foundation

extension TerminalController {
    /// `workspace.group.close`, `.saved`, `.open_saved` and `.delete_saved`.
    ///
    /// Runs on the socket worker because each one waits for files. One short
    /// main-actor hop checks the request, then the work suspends without
    /// holding the main thread or another client's request.
    nonisolated func savedWorkspaceGroupResponse(_ request: ControlRequest) async throws -> String {
        let prepared = try await v2MainAsync {
            self.savedWorkspaceGroupCommand(request).map { command in
                (command: command, handler: AppDelegate.shared.map {
                    SavedWorkspaceGroupSocketHandler(controller: $0.savedWorkspaceGroupController)
                })
            }
        }
        switch prepared {
        case .failure(let refusal):
            return Self.v2Encoder.response(id: request.id, refusal.result)
        case .success((_, nil)):
            return Self.v2Encoder.error(id: request.id, code: "unavailable", message: "AppDelegate not available")
        case .success((let command, let handler?)):
            let result = await handler.run(command)
            switch command {
            case .close, .open: await externalTopologyDidChange()
            case .list, .delete: break
            }
            return Self.v2Encoder.response(id: request.id, result)
        }
    }

    struct SavedWorkspaceGroupRefusal: Error {
        let result: ControlCallResult
    }

    /// Checks a request and finds its window. Requests from a remote host are
    /// refused: these methods close local work, read and delete local files,
    /// and start local terminals and agents.
    func savedWorkspaceGroupCommand(
        _ request: ControlRequest
    ) -> Result<SavedWorkspaceGroupSocketCommand, SavedWorkspaceGroupRefusal> {
        if let relayError = controlRemoteRelayDispatchError(method: request.method, params: request.params) {
            return .failure(SavedWorkspaceGroupRefusal(result: relayError))
        }
        do throws(SavedWorkspaceGroupRefusal) {
            switch request.method {
            case "workspace.group.saved":
                return .success(.list)
            case "workspace.group.close":
                v2RefreshKnownRefs()
                guard let groupId = v2UUIDAny(request.params["group_id"]?.foundationObject) else {
                    throw savedWorkspaceGroupInvalidParams(String(
                        localized: "socket.savedWorkspaceGroups.groupRequired",
                        defaultValue: "Missing or invalid group_id"
                    ))
                }
                let force = try savedWorkspaceGroupFlag("force", in: request)
                let callerPanelId = try savedWorkspaceGroupCaller(in: request)
                let manager = try savedWorkspaceGroupWindow(of: request)
                guard !savedWorkspaceGroupNamesWindow(request)
                    || manager.workspaceGroups.contains(where: { $0.id == groupId }) else {
                    throw savedWorkspaceGroupNotFound(String(
                        localized: "socket.savedWorkspaceGroups.groupNotInWindow",
                        defaultValue: "The group isn't in that window. Nothing was closed."
                    ))
                }
                return .success(.close(
                    groupId: groupId, manager: manager, force: force, callerPanelId: callerPanelId
                ))
            case "workspace.group.open_saved":
                v2RefreshKnownRefs()
                let savedGroup = try savedWorkspaceGroupSelector(in: request)
                let focus = try savedWorkspaceGroupFlag("focus", in: request)
                let asksForCurrentWindow = try savedWorkspaceGroupFlag("current_window", in: request)
                let destination: SavedWorkspaceGroupDestination
                // Naming a window asks for that window.
                if asksForCurrentWindow || savedWorkspaceGroupNamesWindow(request) {
                    let manager = try savedWorkspaceGroupWindow(of: request)
                    destination = .window(manager)
                } else {
                    destination = .newWindow
                }
                return .success(.open(
                    savedGroup: savedGroup,
                    destination: destination,
                    activate: v2FocusAllowed(requested: focus)
                ))
            default:
                let savedGroup = try savedWorkspaceGroupSelector(in: request)
                return .success(.delete(savedGroup: savedGroup))
            }
        } catch {
            return .failure(error)
        }
    }

    private func savedWorkspaceGroupSelector(
        in request: ControlRequest
    ) throws(SavedWorkspaceGroupRefusal) -> String {
        guard case .string(let raw)? = request.params["saved_group"],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw savedWorkspaceGroupInvalidParams(String(
                localized: "socket.savedWorkspaceGroups.savedGroupRequired",
                defaultValue: "Missing or invalid saved_group"
            ))
        }
        return raw
    }

    /// An optional flag, `false` by default. Other types are refused rather
    /// than guessed at, because `force` skips a warning.
    private func savedWorkspaceGroupFlag(
        _ name: String, in request: ControlRequest
    ) throws(SavedWorkspaceGroupRefusal) -> Bool {
        switch request.params[name] {
        case nil, .null?: return false
        case .bool(let value)?: return value
        default:
            throw savedWorkspaceGroupInvalidParams(String(
                localized: "socket.savedWorkspaceGroups.mustBeBoolean",
                defaultValue: "\(name) must be true or false"
            ))
        }
    }

    /// The terminal that sent the request. An ID that matches no tab changes nothing.
    ///
    /// A client can inherit the ID from another tab. If the request also has
    /// `caller_tty`, the terminal the client runs in, only the tab with that
    /// TTY counts. This covers workspace tabs and every Dock.
    private func savedWorkspaceGroupCaller(
        in request: ControlRequest
    ) throws(SavedWorkspaceGroupRefusal) -> UUID? {
        switch request.params["caller_surface_id"] {
        case nil, .null?: return nil
        case .string(let raw)?:
            guard let id = v2UUIDAny(raw) else { return nil }
            switch request.params["caller_tty"] {
            case nil, .null?: return id
            case .string(let tty)?: return savedWorkspaceGroupTab(id, hasTTY: tty) ? id : nil
            default: return nil
            }
        default:
            throw savedWorkspaceGroupInvalidParams(String(
                localized: "socket.savedWorkspaceGroups.callerInvalid",
                defaultValue: "caller_surface_id must be a string"
            ))
        }
    }

    /// Whether this tab, and no other, has the TTY.
    private func savedWorkspaceGroupTab(_ surfaceId: UUID, hasTTY tty: String) -> Bool {
        guard let device = CmuxTopProcessSnapshot.deviceIdentifier(forTTYName: tty),
              let bindings = AppDelegate.shared?.liveAgentDeliveryTTYBindings() else { return false }
        return Set(bindings.filter { $0.ttyDevice == device }.map(\.surfaceId)) == [surfaceId]
    }

    private func savedWorkspaceGroupNamesWindow(_ request: ControlRequest) -> Bool {
        v2HasNonNullParam(request.params.mapValues(\.foundationObject), "window_id")
    }

    private func savedWorkspaceGroupWindow(
        of request: ControlRequest
    ) throws(SavedWorkspaceGroupRefusal) -> TabManager {
        guard let manager = v2ResolveTabManager(params: request.params.mapValues(\.foundationObject)) else {
            throw savedWorkspaceGroupNotFound(String(
                localized: "socket.savedWorkspaceGroups.windowNotFound",
                defaultValue: "That window isn't open."
            ))
        }
        return manager
    }

    private func savedWorkspaceGroupNotFound(_ message: String) -> SavedWorkspaceGroupRefusal {
        SavedWorkspaceGroupRefusal(result: .err(code: "not_found", message: message, data: nil))
    }

    private func savedWorkspaceGroupInvalidParams(_ message: String) -> SavedWorkspaceGroupRefusal {
        SavedWorkspaceGroupRefusal(result: .err(code: "invalid_params", message: message, data: nil))
    }
}
