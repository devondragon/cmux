import CmuxControlSocket
import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupSocketHandler {
    var savedGroupNotFound: ControlCallResult {
        .err(
            code: "not_found",
            message: String(
                localized: "socket.savedWorkspaceGroups.savedGroupNotFound",
                defaultValue: "No saved group has that ID or name."
            ),
            data: nil
        )
    }

    func ambiguousName(ids: [UUID]) -> ControlCallResult {
        .err(
            code: "ambiguous_name",
            message: String(
                localized: "socket.savedWorkspaceGroups.ambiguousName",
                defaultValue: "More than one saved group has that name. Use an ID instead."
            ),
            data: .object(["ids": .array(ids.map { .string($0.uuidString) })])
        )
    }

    func closeFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound:
            return .err(
                code: "not_found",
                message: String(
                    localized: "socket.savedWorkspaceGroups.groupNotFound",
                    defaultValue: "No open group has that ID. Nothing was closed."
                ),
                data: nil
            )
        case .nothingToSave:
            return .err(
                code: "nothing_to_save",
                message: String(
                    localized: "socket.savedWorkspaceGroups.nothingToSave",
                    defaultValue: "None of this group's workspaces can be saved, so nothing was closed."
                ),
                data: nil
            )
        case .needsConfirmation(let review):
            return .err(
                code: "needs_confirmation",
                message: String(
                    localized: "socket.savedWorkspaceGroups.needsConfirmation",
                    defaultValue: "Closing this group would stop work in progress or lose something, so nothing was closed."
                ),
                data: details(of: review)
            )
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            return .err(
                code: "too_many_workspaces",
                message: String(
                    localized: "savedWorkspaceGroups.close.error.tooMany",
                    defaultValue: "A saved group can't have more than \(limit) workspaces, and this one would. Nothing was closed. Move some workspaces out of the group, then try again."
                ),
                data: nil
            )
        case .changedWhileSaving:
            return .err(
                code: "changed_while_saving",
                message: String(
                    localized: "savedWorkspaceGroups.close.error.changed",
                    defaultValue: "The group kept changing while it was being saved, so nothing was closed. Try again."
                ),
                data: nil
            )
        case .alreadyInProgress:
            return inProgress
        case .storage(.unreadable), .storage(.newerFormat):
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.earlierCopy",
                defaultValue: "An earlier saved copy of this group can't be read, so nothing was closed. Delete that saved copy, then try again."
            ))
        case .storage(.notFound), .storage(.writeFailed), .storage(.listFailed), nil:
            let reason = reason(for: error)
            return storageFailure(String(
                localized: "savedWorkspaceGroups.close.error.write",
                defaultValue: "The group couldn't be saved, so nothing was closed. Check that your disk isn't full, then try again.\n\n\(reason)"
            ))
        }
    }

    func openFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound, .storage(.notFound):
            return savedGroupNotFound
        case .alreadyInProgress:
            return inProgress
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            return .err(
                code: "too_many_workspaces",
                message: String(
                    localized: "savedWorkspaceGroups.open.error.tooMany",
                    defaultValue: "One window can't hold that many workspaces. The limit is \(limit). Everything is still saved. Close some workspaces in that window or open fewer groups at once. A group that isn't open yet can also open in a new window."
                ),
                data: nil
            )
        case .storage(.unreadable), .storage(.newerFormat):
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.unreadable",
                defaultValue: "The saved group can't be read. It may be damaged, or saved by a newer version of the app. It is still saved."
            ))
        default:
            let reason = reason(for: error)
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.openFailed",
                defaultValue: "The group didn't open. It is still saved. Try again.\n\n\(reason)"
            ))
        }
    }

    func deleteFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound, .storage(.notFound):
            return savedGroupNotFound
        case .alreadyInProgress:
            return inProgress
        default:
            let reason = reason(for: error)
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.deleteFailed",
                defaultValue: "The saved group wasn't deleted. Try again.\n\n\(reason)"
            ))
        }
    }

    func listFailure(_ error: any Error) -> ControlCallResult {
        let reason = reason(for: error)
        return storageFailure(String(
            localized: "socket.savedWorkspaceGroups.listFailed",
            defaultValue: "The folder with the saved groups couldn't be read. This error didn't change any saved group.\n\n\(reason)"
        ))
    }

    private var inProgress: ControlCallResult {
        .err(
            code: "in_progress",
            message: String(
                localized: "savedWorkspaceGroups.error.inProgress",
                defaultValue: "The group is being closed or opened right now. Try again in a moment."
            ),
            data: nil
        )
    }

    private func storageFailure(_ message: String) -> ControlCallResult {
        .err(code: "storage_error", message: message, data: nil)
    }

    private func reason(for error: any Error) -> String {
        switch error as? SavedWorkspaceGroupError {
        case .storage(.writeFailed(let reason)), .storage(.listFailed(let reason)): reason
        default: error.localizedDescription
        }
    }

    private func details(of review: SavedWorkspaceGroupCloseReview) -> JSONValue {
        .object([
            "busy": .array(review.busy.map { item in
                .object([
                    "workspace_id": .string(item.workspaceId.uuidString),
                    "surface_id": .string(item.panelId.uuidString),
                    "workspace_title": .string(item.workspaceTitle),
                    "tab_title": .string(item.tabTitle),
                ])
            }),
            "unsavable": .array(review.unsavable.map { workspace in
                .object([
                    "workspace_id": .string(workspace.workspaceId.uuidString),
                    "title": .string(workspace.title),
                ])
            }),
        ])
    }
}
